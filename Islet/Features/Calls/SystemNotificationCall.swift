import AppKit
import ApplicationServices

/// Answers/declines a call that was detected only from its macOS notification (e.g. Google Meet in
/// Chrome, FaceTime) by pressing the notification banner's own Accept/Decline button via Accessibility.
/// Used when there's no app call window to OCR (so `IncomingCall.canAnswer` is false).
enum SystemNotificationCall {
    private static let acceptWords = ["accept", "answer", "join", "принять", "ответить", "qabul"]
    private static let declineWords = ["decline", "reject", "dismiss", "отклон", "rad"]
    private static let ignoreWords = ["close", "option", "snooze", "настрой"]

    @discardableResult
    static func press(accept: Bool) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        for bundle in ["com.apple.notificationcenterui", "com.apple.UserNotificationCenter"] {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else { continue }
            for window in windows {
                var buttons: [(element: AXUIElement, label: String, x: CGFloat)] = []
                collectButtons(window, into: &buttons, depth: 0)
                guard let target = chooseButton(buttons, accept: accept) else { continue }
                let result = AXUIElementPerformAction(target, kAXPressAction as CFString)
                IsletLog.write("calls", "notification \(accept ? "accept" : "decline") press → \(result == .success)")
                if result == .success { return true }
            }
        }
        IsletLog.write("calls", "notification call button not found (accept=\(accept))")
        return false
    }

    private static func collectButtons(_ element: AXUIElement, into out: inout [(element: AXUIElement, label: String, x: CGFloat)], depth: Int) {
        guard depth < 12 else { return }
        var roleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef)
        if (roleRef as? String) == (kAXButtonRole as String) {
            out.append((element, label(of: element).lowercased(), positionX(of: element)))
        }
        var childrenRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
           let children = childrenRef as? [AXUIElement] {
            for child in children { collectButtons(child, into: &out, depth: depth + 1) }
        }
    }

    private static func chooseButton(_ buttons: [(element: AXUIElement, label: String, x: CGFloat)], accept: Bool) -> AXUIElement? {
        let words = accept ? acceptWords : declineWords
        if let match = buttons.first(where: { b in words.contains(where: { b.label.contains($0) }) }) {
            return match.element
        }
        // Positional fallback: accept is the rightmost action, decline the leftmost — ignoring Close/Options.
        let candidates = buttons.filter { b in !ignoreWords.contains(where: { b.label.contains($0) }) }
        guard candidates.count >= 1 else { return nil }
        return accept ? candidates.max(by: { $0.x < $1.x })?.element : candidates.min(by: { $0.x < $1.x })?.element
    }

    private static func label(of element: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &value) == .success,
               let text = value as? String, !text.isEmpty {
                return text
            }
        }
        return ""
    }

    private static func positionX(of element: AXUIElement) -> CGFloat {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return 0 }
        var point = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &point)
        return point.x
    }
}
