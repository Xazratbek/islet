import AppKit
import ApplicationServices

/// Walks messenger windows through Accessibility looking for call controls. Telegram and WhatsApp
/// show their own call window instead of posting a notification, so this is how calls are seen.
/// All AX traffic runs on a private queue; events are reported through `onEvent`.
final class CallWindowScanner: @unchecked Sendable {
    enum Event: Sendable {
        case incoming(IncomingCall)
        /// The Accept button went away while the call controls stayed: the call was answered
        /// (or an outgoing call started).
        case ongoing(id: String, bundleID: String, caller: String, isVideo: Bool)
        case ended(id: String)
    }

    enum Control { case accept, decline, hangUp }

    static let callApps: Set<String> = [
        "ru.keepcoder.telegram", "org.telegram.desktop", "com.tdesktop.telegram",
        "net.whatsapp.whatsapp", "desktop.whatsapp", "whatsapp",
        "com.apple.facetime", "com.viber.osx", "com.skype.skype", "us.zoom.xos",
        "com.microsoft.teams2", "com.hnc.discord", "com.tinyspeck.slackmacgap",
    ]

    static func isCallApp(_ bundleID: String) -> Bool {
        callApps.contains(bundleID.lowercased())
    }

    var onEvent: (@Sendable (Event) -> Void)?

    private enum CallState { case none, incoming, ongoing }

    private struct Tracked {
        let element: AXUIElement
        let pid: pid_t
        let bundleID: String
        var state: CallState = .none
        var lastScan = Date.distantPast
        var caller = ""
        var isVideo = false
        var controls: [Control: AXUIElement] = [:]
    }

    private struct Summary {
        var controls: [Control: AXUIElement] = [:]
        var hasMute = false
        var texts: [String] = []
        var labels: Set<String> = []
        var title = ""
    }

    private let queue = DispatchQueue(label: "uz.xazratbek.Islet.calls", qos: .userInitiated)
    private var windows: [String: Tracked] = [:]
    private var isScanning = false

    // Button labels in English, Russian and Uzbek.
    private static let acceptPattern = try! NSRegularExpression(
        pattern: #"^(accept|answer|accept call|answer call|accept video call|accept audio call|accept voice call|принять|ответить|qabul qilish|javob berish)\b"#,
        options: [.caseInsensitive]
    )
    private static let declinePattern = try! NSRegularExpression(
        pattern: #"^(decline|reject|ignore|decline call|отклонить|сбросить|rad etish|bekor qilish)\b"#,
        options: [.caseInsensitive]
    )
    private static let hangUpPattern = try! NSRegularExpression(
        pattern: #"^(end|end call|hang ?up|leave|leave call|завершить|положить трубку|tugatish|yakunlash)\b"#,
        options: [.caseInsensitive]
    )
    private static let mutePattern = try! NSRegularExpression(
        pattern: #"^(mute|unmute|microphone|mic|выключить микрофон|микрофон|ovozsiz)\b"#,
        options: [.caseInsensitive]
    )
    private static let callWordsPattern = try! NSRegularExpression(
        pattern: #"call|calling|ringing|video|audio|voice|encrypted|end-to-end|звон|вызов|видео|qo['‘’ʻ`]?ng['‘’ʻ`]?iroq|→"#,
        options: [.caseInsensitive]
    )

    func scan(_ targets: [(pid: pid_t, bundleID: String)]) {
        queue.async { [self] in
            guard !isScanning else { return }
            isScanning = true
            defer { isScanning = false }
            performScan(targets)
        }
    }

    func press(_ control: Control, callID: String) {
        queue.async { [self] in
            guard let tracked = windows[callID] else { return }
            let target = tracked.controls[control] ?? (control == .decline ? tracked.controls[.hangUp] : nil)
            guard let target else { return }
            AXUIElementPerformAction(target, kAXPressAction as CFString)
            windows[callID]?.lastScan = .distantPast
        }
    }

    /// Brings the call window forward.
    func raise(callID: String) {
        queue.async { [self] in
            guard let tracked = windows[callID] else { return }
            AXUIElementPerformAction(tracked.element, kAXRaiseAction as CFString)
            DispatchQueue.main.async {
                NSRunningApplication(processIdentifier: tracked.pid)?.activate()
            }
        }
    }

    func reset() {
        queue.async { [self] in windows.removeAll() }
    }

    // MARK: - Scanning

    private func performScan(_ targets: [(pid: pid_t, bundleID: String)]) {
        let now = Date()
        var seen = Set<String>()

        for target in targets {
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            guard let list = copy(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }

            for window in list {
                let key = "\(target.pid)-\(CFHash(window))"
                seen.insert(key)
                var tracked = windows[key] ?? Tracked(element: window, pid: target.pid, bundleID: target.bundleID)
                // Call windows are re-checked every tick; quiet windows every few seconds.
                let interval: TimeInterval = tracked.state == .none ? 4 : 0
                guard now.timeIntervalSince(tracked.lastScan) >= interval else {
                    windows[key] = tracked
                    continue
                }
                tracked.lastScan = now
                let summary = summarize(window)
                if isNewWindow(key) { log(summary, bundleID: target.bundleID, window: window) }
                update(&tracked, key: key, with: summary)
                windows[key] = tracked
            }
        }

        for (key, tracked) in windows where !seen.contains(key) {
            if tracked.state != .none { onEvent?(.ended(id: key)) }
            windows.removeValue(forKey: key)
        }
    }

    private var loggedKeys = Set<String>()
    private let startDate = Date()

    private func isNewWindow(_ key: String) -> Bool {
        loggedKeys.insert(key).inserted && Date().timeIntervalSince(startDate) > 5
    }

    /// Local diagnostics (~/Library/Application Support/Islet/call-windows.log): what each new
    /// messenger window exposes, so call detection can be tuned for apps that label buttons oddly.
    private func log(_ summary: Summary, bundleID: String, window: AXUIElement) {
        var size = CGSize.zero
        if let value = copy(window, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(bundleID) size=\(Int(size.width))x\(Int(size.height)) title=\(summary.title) buttons=\(summary.labels.sorted()) controls=\(summary.controls.keys.map { "\($0)" }.sorted()) texts=\(summary.texts.prefix(8))\n"
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Islet/call-windows.log")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           (attributes[.size] as? Int ?? 0) > 200_000 {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func update(_ tracked: inout Tracked, key: String, with summary: Summary) {
        let hasAccept = summary.controls[.accept] != nil
        let hasEnd = summary.controls[.decline] != nil || summary.controls[.hangUp] != nil
        tracked.controls = summary.controls

        let newState: CallState
        if hasAccept && hasEnd {
            newState = .incoming
        } else if summary.controls[.hangUp] != nil && (tracked.state != .none || summary.hasMute) {
            newState = .ongoing
        } else {
            newState = .none
        }

        if newState != .none {
            let caller = Self.callerName(from: summary, bundleID: tracked.bundleID)
            if !caller.isEmpty { tracked.caller = caller }
            let everything = (summary.texts + Array(summary.labels) + [summary.title]).joined(separator: " ").lowercased()
            tracked.isVideo = everything.contains("video") || everything.contains("видео") || everything.contains("camera")
        }

        defer { tracked.state = newState }
        guard newState != tracked.state else { return }

        switch newState {
        case .incoming:
            let detail = Self.detail(from: summary) ?? (tracked.isVideo ? "Incoming video call" : "Incoming call")
            onEvent?(.incoming(IncomingCall(
                id: key,
                bundleID: tracked.bundleID,
                caller: tracked.caller.isEmpty ? "Unknown" : tracked.caller,
                detail: detail,
                isVideo: tracked.isVideo,
                canAnswer: true
            )))
        case .ongoing:
            onEvent?(.ongoing(id: key, bundleID: tracked.bundleID, caller: tracked.caller, isVideo: tracked.isVideo))
        case .none:
            onEvent?(.ended(id: key))
        }
    }

    /// Breadth-first walk with a node budget so big chat windows stay cheap.
    private func summarize(_ window: AXUIElement) -> Summary {
        var summary = Summary()
        summary.title = (copy(window, kAXTitleAttribute) as? String) ?? ""
        var pending: [(AXUIElement, Int)] = [(window, 0)]
        var index = 0
        let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray

        while index < pending.count && index < 450 {
            let (element, depth) = pending[index]
            index += 1
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
                  let values = raw as? [AnyObject], values.count == 5 else { continue }
            let role = values[0] as? String ?? ""
            let title = (values[1] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let description = (values[2] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value = (values[3] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if role == kAXButtonRole as String || role == "AXCheckBox" {
                for label in [title, description] where !label.isEmpty {
                    summary.labels.insert(label)
                    classify(label, element: element, into: &summary)
                }
            } else if role == kAXStaticTextRole as String || role == "AXHeading" {
                let text = value.isEmpty ? (title.isEmpty ? description : title) : value
                if !text.isEmpty && summary.texts.count < 30 { summary.texts.append(text) }
            }

            if depth < 14, let children = values[4] as? [AXUIElement] {
                pending.append(contentsOf: children.map { ($0, depth + 1) })
            }
        }
        return summary
    }

    private func classify(_ label: String, element: AXUIElement, into summary: inout Summary) {
        let range = NSRange(label.startIndex..., in: label)
        if Self.acceptPattern.firstMatch(in: label, range: range) != nil {
            summary.controls[.accept] = summary.controls[.accept] ?? element
        } else if Self.declinePattern.firstMatch(in: label, range: range) != nil {
            summary.controls[.decline] = summary.controls[.decline] ?? element
        } else if Self.hangUpPattern.firstMatch(in: label, range: range) != nil {
            summary.controls[.hangUp] = summary.controls[.hangUp] ?? element
        } else if Self.mutePattern.firstMatch(in: label, range: range) != nil {
            summary.hasMute = true
        }
    }

    private static func callerName(from summary: Summary, bundleID: String) -> String {
        let appName = bundleID.lowercased().contains("whatsapp") ? "whatsapp" : (bundleID.lowercased().contains("telegram") ? "telegram" : "")
        let candidates = [summary.title] + summary.texts
        for text in candidates {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...60).contains(trimmed.count), !summary.labels.contains(trimmed) else { continue }
            let lower = trimmed.lowercased()
            if !appName.isEmpty && lower == appName { continue }
            if callWordsPattern.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil { continue }
            if trimmed.allSatisfy({ $0.isNumber || $0 == ":" }) { continue }  // call timer
            return trimmed
        }
        return ""
    }

    private static func detail(from summary: Summary) -> String? {
        summary.texts.first { text in
            text.count <= 50 && callWordsPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    #if DEBUG
    /// Writes the AX tree of every window of the given apps, for tuning call detection.
    func dump(_ targets: [(pid: pid_t, bundleID: String)], to url: URL) {
        queue.async { [self] in
            var lines: [String] = ["trusted=\(AXIsProcessTrusted()) targets=\(targets.map(\.bundleID))"]
            for target in targets {
                let app = AXUIElementCreateApplication(target.pid)
                var raw: AnyObject?
                let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
                lines.append("\(target.bundleID) windows error=\(error.rawValue) count=\((raw as? [AXUIElement])?.count ?? -1)")
                guard let list = raw as? [AXUIElement] else { continue }
                for window in list {
                    lines.append("=== \(target.bundleID) window: \((copy(window, kAXTitleAttribute) as? String) ?? "")")
                    walk(window, depth: 0, budget: 600, into: &lines)
                }
            }
            try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func walk(_ element: AXUIElement, depth: Int, budget: Int, into lines: inout [String]) {
        guard lines.count < budget, depth < 16 else { return }
        let role = copy(element, kAXRoleAttribute) as? String ?? "?"
        let title = copy(element, kAXTitleAttribute) as? String ?? ""
        let description = copy(element, kAXDescriptionAttribute) as? String ?? ""
        let value = copy(element, kAXValueAttribute).map { "\($0)" } ?? ""
        lines.append(String(repeating: "  ", count: depth) + "\(role) t=\(title) d=\(description) v=\(value.prefix(60))")
        for child in (copy(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            walk(child, depth: depth + 1, budget: budget, into: &lines)
        }
    }
    #endif
}
