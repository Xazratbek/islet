import AppKit
import ScreenCaptureKit
import Vision

/// Fallback for messengers whose call window exposes nothing to Accessibility (Telegram draws its
/// own controls). Small on-screen windows of call apps are captured and read with Vision OCR:
/// "Accept" + "End" means ringing, "End" + a timer means a call in progress. The caller's name is
/// the largest other line, and the island's buttons click where the app's own buttons are.
/// Needs Screen & System Audio Recording (capture) and Accessibility (clicking).
@MainActor
final class VisualCallDetector {
    var onEvent: ((CallWindowScanner.Event) -> Void)?

    private enum CallState { case none, incoming, ongoing }

    private struct WindowState {
        var state: CallState = .none
        var misses = 0
        var goneCount = 0
        var lastCheck = Date.distantPast
        var buttons: [CallWindowScanner.Control: CGPoint] = [:]
        var pid: pid_t = 0
        /// mm:ss values seen on the previous read, to tell a running call timer from static
        /// chat timestamps ("21:55", voice-message lengths) that never change.
        var timers: [Int] = []
        var timersRead = Date.distantPast
    }

    private var windows: [CGWindowID: WindowState] = [:]
    private var isReading = false
    private var lastCandidateKey = ""
    private var lastForeignKey = ""

    /// Diagnostic only: records non-messenger call-sized on-screen windows (the system CallKit UI).
    private func scanForeignCallWindows(_ info: [[String: Any]], messengerPIDs: Set<pid_t>) {
        var foreign: [String] = []
        for window in info {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, !messengerPIDs.contains(pid),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let w = bounds["Width"] ?? 0, h = bounds["Height"] ?? 0
            guard (180...720).contains(w), (260...920).contains(h) else { continue }
            let owner = (window[kCGWindowOwnerName as String] as? String) ?? "?"
            // Skip obvious non-call apps (editors, browsers) to keep the signal clean.
            foreign.append("\(owner) \(Int(w))x\(Int(h))")
        }
        let key = foreign.sorted().joined(separator: ",")
        if !foreign.isEmpty, key != lastForeignKey {
            lastForeignKey = key
            IsletLog.write("calls", "foreign call-sized windows: \(key)")
        } else if foreign.isEmpty {
            lastForeignKey = ""
        }
    }

    private static let acceptWords = ["accept", "answer", "принять", "ответить", "qabul qilish", "qabul"]
    private static let declineWords = ["decline", "reject", "отклонить", "rad etish"]
    private static let endWords = ["end", "end call", "hang up", "leave", "завершить", "tugatish", "yakunlash"]
    private static let callWordsPattern = try! NSRegularExpression(
        pattern: #"calling|ringing|incoming|requesting|connecting|exchanging|video call|voice call|audio call|звон|вызов|соедин|qo['‘’ʻ`]?ng['‘’ʻ`]?iroq|→|^\d{1,2}:\d{2}(:\d{2})?$"#,
        options: [.caseInsensitive]
    )
    /// Strong "a call is ringing in *to* me right now" words — enough on their own to show a card
    /// even when the Accept/Decline buttons are icon-only (WhatsApp) and carry no readable text.
    /// Deliberately excludes a bare "calling": an *outgoing* call shows "calling +49 172…", which
    /// must NOT pop an incoming Accept/Decline card for the user's own call.
    private static let incomingPattern = try! NSRegularExpression(
        pattern: #"is calling|incoming call|incoming video|incoming voice|wants to|звон[ио]т|входящ|вызыва|qo['‘’ʻ`]?ng['‘’ʻ`]?iroq qilmoqda|chaqirmoqda"#,
        options: [.caseInsensitive]
    )
    /// A running mm:ss timer means the call is already connected.
    private static let timerPattern = try! NSRegularExpression(pattern: #"^\d{1,2}:\d{2}(:\d{2})?$"#)
    /// Call windows are sparse (a name, a timer, a few buttons). A chat window read by OCR has
    /// dozens of lines — and its history ("Video call", timestamps) looks like a call.
    private static let maxCallWindowLines = 40
    private static let buttonNoise: Set<String> = ["mute", "unmute", "camera", "video", "screen", "share", "speaker", "микрофон", "камера", "settings"]

    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }

    func tick(_ apps: [(pid: pid_t, bundleID: String)], skipping handledBundles: Set<String>) {
        guard Self.canCapture else { return }
        let pids = Dictionary(apps.map { ($0.pid, $0.bundleID) }, uniquingKeysWith: { first, _ in first })
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []

        var candidates: [(id: CGWindowID, pid: pid_t, bundleID: String, frame: CGRect)] = []
        var largest: [pid_t: CGFloat] = [:]
        var counts: [pid_t: Int] = [:]
        for window in info {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pids[pid] != nil,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            counts[pid, default: 0] += 1
            largest[pid] = max(largest[pid] ?? 0, (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0))
        }
        for window in info {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, let bundleID = pids[pid],
                  !handledBundles.contains(bundleID.lowercased()),
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let id = window[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
            let frame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            // Call windows are mid-sized; the app's main (chat) window is wide, so skip the widest
            // window per app when the app has more than one window open.
            guard (200...1200).contains(frame.width), (220...1000).contains(frame.height) else { continue }
            if frame.width > 900, frame.width * frame.height >= (largest[pid] ?? 0), (counts[pid] ?? 0) > 1 { continue }
            candidates.append((id, pid, bundleID, frame))
        }

        let candidateKey = candidates.map { "\($0.id)" }.sorted().joined(separator: ",")
        if !candidates.isEmpty, candidateKey != lastCandidateKey {
            IsletLog.write("calls", "candidates: " + candidates.map { "\($0.bundleID.suffix(12)) \(Int($0.frame.width))x\(Int($0.frame.height))" }.joined(separator: ", "))
        }
        lastCandidateKey = candidateKey

        // WhatsApp's incoming-call UI is drawn by a macOS CallKit service, not WhatsApp itself,
        // so it never shows up as a messenger-owned candidate. When no candidate is found while a
        // messenger is running, log any system-owned call-sized window to learn which process to watch.
        if candidates.isEmpty {
            scanForeignCallWindows(info, messengerPIDs: Set(pids.keys))
        }

        let visible = Set(candidates.map(\.id))
        for id in visible { windows[id]?.goneCount = 0 }
        for (id, var state) in windows where !visible.contains(id) {
            state.goneCount += 1
            // A call window briefly leaves the on-screen list during Mission Control / a space
            // switch (three-finger swipe up). End the call only after it's been gone a while, so
            // the in-call timer doesn't reset every time the user peeks at Mission Control.
            if state.goneCount >= 6 {
                if state.state != .none { onEvent?(.ended(id: "v\(id)")) }
                windows.removeValue(forKey: id)
            } else {
                windows[id] = state
            }
        }

        guard !isReading else { return }
        let now = Date()
        // Read the most overdue window; quiet windows are re-read rarely.
        let due = candidates.filter { candidate in
            let state = windows[candidate.id] ?? WindowState()
            let interval: TimeInterval = state.state != .none ? 1 : (state.misses >= 2 ? 8 : 1)
            return now.timeIntervalSince(state.lastCheck) >= interval
        }
        // Read a brand-new window first — a just-appeared call window must be caught fastest.
        let sorted = due.sorted { windows[$0.id] == nil && windows[$1.id] != nil }
        guard let target = sorted.first else { return }
        windows[target.id, default: WindowState()].lastCheck = now
        windows[target.id]?.pid = target.pid
        isReading = true

        Task { [weak self] in
            let lines = await Self.readText(windowID: target.id, frame: target.frame)
            guard let self else { return }
            self.isReading = false
            IsletLog.write("calls", "OCR \(target.bundleID.suffix(12)) \(Int(target.frame.width))x\(Int(target.frame.height)) → \(lines.count) lines: \(lines.prefix(12).map(\.text))")
            self.apply(lines, to: target)
        }
    }

    func press(_ control: CallWindowScanner.Control, callID: String) {
        guard callID.hasPrefix("v"), let id = CGWindowID(callID.dropFirst()), let state = windows[id] else { return }
        guard let point = state.buttons[control] ?? (control == .decline ? state.buttons[.hangUp] : state.buttons[.decline]) else { return }
        NSRunningApplication(processIdentifier: state.pid)?.activate()
        Task {
            try? await Task.sleep(for: .milliseconds(160))
            Self.click(at: point)
            self.windows[id]?.lastCheck = .distantPast
        }
    }

    func raise(callID: String) {
        guard callID.hasPrefix("v"), let id = CGWindowID(callID.dropFirst()), let state = windows[id] else { return }
        NSRunningApplication(processIdentifier: state.pid)?.activate()
    }

    // MARK: - Classification

    private struct Line {
        let text: String
        let box: CGRect  // Vision normalized, origin bottom-left
    }

    private func apply(_ lines: [Line], to target: (id: CGWindowID, pid: pid_t, bundleID: String, frame: CGRect)) {
        guard var state = windows[target.id] else { return }
        let lowered = lines.map { ($0, $0.text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) }
        func find(_ words: [String]) -> Line? {
            lowered.first { _, text in words.contains(text) }?.0
        }
        let accept = find(Self.acceptWords)
        let decline = find(Self.declineWords)
        let end = find(Self.endWords)
        func matches(_ regex: NSRegularExpression) -> Bool {
            lines.contains { regex.firstMatch(in: $0.text, range: NSRange($0.text.startIndex..., in: $0.text)) != nil }
        }
        let hasCallWords = matches(Self.callWordsPattern)
        let hasIncomingWords = matches(Self.incomingPattern)
        let hasTimer = matches(Self.timerPattern)
        let timers = lines.compactMap { Self.timerSeconds($0.text) }
        let isTicking = Self.isTicking(now: timers, before: state.timers, elapsed: Date().timeIntervalSince(state.timersRead))
        state.timers = timers
        state.timersRead = Date()

        let newState: CallState
        if lines.count > Self.maxCallWindowLines {
            newState = .none                                       // a chat window, not a call UI
        } else if accept != nil && (decline != nil || end != nil) {
            newState = .incoming                                   // text buttons (Telegram)
        } else if hasIncomingWords && end == nil && !hasTimer {
            newState = .incoming                                   // icon-only ring screen (WhatsApp)
        } else if (end != nil || decline != nil) && hasCallWords {
            newState = .ongoing
        } else if hasTimer && hasCallWords && (isTicking || state.state == .ongoing) {
            // A timer alone only starts a call once it is seen running; an established call
            // stays up on a static read so one OCR hiccup doesn't end it.
            newState = .ongoing
        } else {
            newState = .none
        }

        // Buttons are circles drawn just above their labels.
        func point(for line: Line?) -> CGPoint? {
            guard let line else { return nil }
            let x = target.frame.minX + line.box.midX * target.frame.width
            let labelY = target.frame.minY + (1 - line.box.midY) * target.frame.height
            return CGPoint(x: x, y: labelY - 36)
        }
        state.buttons = [:]
        state.buttons[.accept] = point(for: accept)
        state.buttons[.decline] = point(for: decline)
        state.buttons[.hangUp] = point(for: end)
        state.misses = newState == .none ? state.misses + 1 : 0

        let id = "v\(target.id)"
        let previous = state.state
        state.state = newState
        windows[target.id] = state
        IsletLog.write("calls", "classify \(target.bundleID.suffix(12)): accept=\(accept != nil) decline=\(decline != nil) end=\(end != nil) callWords=\(hasCallWords) → \(newState) (was \(previous))")
        guard newState != previous else { return }

        let caller = Self.callerName(from: lines) ?? AppInfo.name(for: target.bundleID)
        let isVideo = lines.contains { $0.text.lowercased().contains("video") || $0.text.lowercased().contains("видео") }
        switch newState {
        case .incoming:
            onEvent?(.incoming(IncomingCall(
                id: id, bundleID: target.bundleID, caller: caller,
                detail: isVideo ? "Incoming video call" : "Incoming call",
                isVideo: isVideo, canAnswer: accept != nil && AXIsProcessTrusted()
            )))
        case .ongoing:
            onEvent?(.ongoing(id: id, bundleID: target.bundleID, caller: caller, isVideo: isVideo))
        case .none:
            onEvent?(.ended(id: id))
        }
    }

    /// "0:14" / "1:02:03" → seconds; nil for anything else.
    private static func timerSeconds(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard timerPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil else { return nil }
        return trimmed.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    /// True when some timer moved forward by about the time between the two reads.
    private static func isTicking(now: [Int], before: [Int], elapsed: TimeInterval) -> Bool {
        guard !before.isEmpty, elapsed < 20 else { return false }
        let limit = Int(elapsed.rounded(.up)) + 2
        return now.contains { current in
            before.contains { previous in (1...limit).contains(current - previous) }
        }
    }

    private static func callerName(from lines: [Line]) -> String? {
        let words = Set(acceptWords + declineWords + endWords).union(buttonNoise)
        return lines
            .filter { line in
                let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard (2...50).contains(text.count), !words.contains(text.lowercased()) else { return false }
                return callWordsPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil
            }
            .max { $0.box.height < $1.box.height }?
            .text
    }

    // MARK: - Capture, OCR, click

    private static func readText(windowID: CGWindowID, frame: CGRect) async -> [Line] {
        do {
            // Capture the DISPLAY and crop to the window rect, not the window filter:
            // a single-window filter returns a blank image for Metal/GPU-drawn call windows
            // (Telegram's call UI), which is why OCR saw 0 lines.
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            guard let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else {
                return []
            }
            let scale = 2
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = CGRect(
                x: frame.minX - display.frame.minX, y: frame.minY - display.frame.minY,
                width: frame.width, height: frame.height
            )
            configuration.width = Int(frame.width) * scale
            configuration.height = Int(frame.height) * scale
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: display, excludingWindows: []),
                configuration: configuration
            )
            return await Task.detached(priority: .userInitiated) { recognize(image) }.value
        } catch {
            IsletLog.write("calls", "capture error: \(error.localizedDescription)")
            return []
        }
    }

    nonisolated private static func recognize(_ image: CGImage) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US", "ru-RU"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            return Line(text: candidate.string, box: observation.boundingBox)
        }
    }

    /// Clicks at a global (top-left origin) point and puts the pointer back.
    private static func click(at point: CGPoint) {
        let original = CGEvent(source: nil)?.location
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        if let original {
            CGWarpMouseCursorPosition(original)
        }
    }
}
