import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Watches a lone modifier key for dictation: hold to talk, or tap once for hands-free and tap
/// again to stop. Shift held at any point routes the result to Reminders. Esc cancels.
///
/// It's an active event tap (events always pass through unchanged): a listen-only tap would need
/// the separate Input Monitoring permission and silently gets no key events without it, while an
/// active tap only needs Accessibility. Because every key press on the system waits for an active
/// tap, it runs on its own thread — never on the main thread, where a busy UI or a menu's
/// tracking loop would stall typing everywhere.
final class DictationHotkey: @unchecked Sendable {
    enum Event {
        /// Key went down; `reminder` is true when Shift is held.
        case press(reminder: Bool)
        /// Released after a hold: stop and transcribe.
        case release
        /// Released after a quick tap: keep listening hands-free.
        case latch
        /// Another key was typed with the modifier (a shortcut, not dictation), or Esc.
        case cancel
        case shift
    }

    var handler: (@MainActor (Event) -> Void)?

    private let lock = NSLock()
    // State below is guarded by `lock`: the tap thread and the main thread both touch it.
    private var key: DictationKey = .off
    private var isDown = false
    private var pressDate = Date.distantPast
    private var typedDuringHold = false
    /// True between a latching tap and the tap that ends hands-free dictation.
    private var isLatched = false
    private var isEndingLatch = false

    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    private static let tapThreshold: TimeInterval = 0.3

    var isRunning: Bool { lock.withLock { tap != nil } }

    /// Dictation ended on its own (error, To-Do button): the next tap starts fresh.
    func clearLatch() {
        lock.withLock { isLatched = false }
    }

    @discardableResult
    func apply(_ key: DictationKey) -> Bool {
        lock.withLock {
            self.key = key
            isDown = false
            isLatched = false
            isEndingLatch = false
        }
        guard key != .off else { stop(); return true }
        return start()
    }

    private func start() -> Bool {
        guard !isRunning else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue) | CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            if let refcon {
                Unmanaged<DictationHotkey>.fromOpaque(refcon).takeUnretainedValue().process(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            IsletLog.write("voice", "dictation key tap could not be created")
            return false
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let loop = CFRunLoopGetCurrent()
            self?.lock.withLock { self?.runLoop = loop }
            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "Islet dictation key"
        thread.qualityOfService = .userInteractive
        lock.withLock { self.tap = tap }
        thread.start()
        ready.wait()
        IsletLog.write("voice", "dictation key armed: \(lock.withLock { key.rawValue })")
        return true
    }

    func stop() {
        let (tap, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            let pair = (self.tap, self.runLoop)
            self.tap = nil
            self.runLoop = nil
            return pair
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop { CFRunLoopStop(loop) }
    }

    private static func keyCode(_ key: DictationKey) -> Int64 {
        switch key {
        case .off: -1
        case .rightOption: Int64(kVK_RightOption)
        case .rightCommand: Int64(kVK_RightCommand)
        case .fn: Int64(kVK_Function)
        }
    }

    private static func flag(_ key: DictationKey) -> CGEventFlags {
        switch key {
        case .off: []
        case .rightOption: .maskAlternate
        case .rightCommand: .maskCommand
        case .fn: .maskSecondaryFn
        }
    }

    /// Runs on the tap thread: decide quickly, hand the event to the main thread.
    private func process(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = lock.withLock({ self.tap }) { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let outcome = lock.withLock { () -> Event? in
            if type == .keyDown {
                if code == Int64(kVK_Escape), isDown || isLatched {
                    isDown = false
                    isLatched = false
                    return .cancel
                }
                if isDown && !isLatched {
                    typedDuringHold = true
                    isDown = false
                    return .cancel
                }
                return nil
            }
            guard type == .flagsChanged else { return nil }
            if code == Int64(kVK_Shift) || code == Int64(kVK_RightShift) {
                return (isDown || isLatched) && flags.contains(.maskShift) ? .shift : nil
            }
            guard code == Self.keyCode(key) else { return nil }
            let pressed = flags.contains(Self.flag(key))
            if pressed && !isDown {
                isDown = true
                typedDuringHold = false
                pressDate = Date()
                if isLatched {
                    // Second tap ends hands-free dictation; its key-up is ignored.
                    isLatched = false
                    isEndingLatch = true
                    return .release
                }
                return .press(reminder: flags.contains(.maskShift))
            }
            if !pressed && isDown {
                isDown = false
                if isEndingLatch { isEndingLatch = false; return nil }
                guard !typedDuringHold else { return nil }
                if Date().timeIntervalSince(pressDate) < Self.tapThreshold {
                    isLatched = true
                    return .latch
                }
                return .release
            }
            return nil
        }
        if let outcome { send(outcome) }
    }

    private func send(_ event: Event) {
        IsletLog.write("voice", "dictation key: \(event)")
        let handler = self.handler
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler?(event) }
        }
    }
}
