import AppKit
import ApplicationServices

/// Intercepts volume/brightness/backlight keys (NX_SYSDEFINED aux-control events) so the
/// system HUD never appears. Requires Accessibility permission.
final class MediaKeyTap {
    enum Key {
        case volumeUp, volumeDown, mute, brightnessUp, brightnessDown, keyboardUp, keyboardDown

        init?(code: Int) {
            switch code {
            case 0: self = .volumeUp
            case 1: self = .volumeDown
            case 7: self = .mute
            case 2: self = .brightnessUp
            case 3: self = .brightnessDown
            case 21: self = .keyboardUp
            case 22: self = .keyboardDown
            default: return nil
            }
        }
    }

    /// Return true to consume the event. Called on the main thread.
    var handler: (@MainActor (Key, _ isKeyDown: Bool, NSEvent.ModifierFlags) -> Bool)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }

        let systemDefined: UInt64 = 14
        let mask = CGEventMask(1 << systemDefined)
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            return tap.process(type: type, event: event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    private func process(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14,
              let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let keyCode = (data1 & 0xFFFF_0000) >> 16
        let keyFlags = data1 & 0x0000_FFFF
        let isKeyDown = ((keyFlags & 0xFF00) >> 8) == 0x0A

        guard let key = Key(code: keyCode), let handler else {
            return Unmanaged.passUnretained(event)
        }
        let consumed = MainActor.assumeIsolated {
            handler(key, isKeyDown, nsEvent.modifierFlags)
        }
        return consumed ? nil : Unmanaged.passUnretained(event)
    }
}
