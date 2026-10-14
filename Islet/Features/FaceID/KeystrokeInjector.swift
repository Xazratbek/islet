import Foundation
import ApplicationServices
import CoreGraphics

/// Synthesizes keystrokes via CGEvent, posted at the HID tap so they reach the lock screen's secure
/// password field (Secure Event Input blocks *reading* keystrokes there, but injection still lands).
/// Adapted from jonnyoo/glance (MIT). This is what actually unlocks the Mac: it types the user's own
/// stored password into the login window, after the camera has recognized them.
enum KeystrokeError: LocalizedError {
    case accessibilityNotGranted, eventCreationFailed

    var errorDescription: String? {
        switch self {
        case .accessibilityNotGranted: "Accessibility permission required (System Settings → Privacy & Security → Accessibility)."
        case .eventCreationFailed: "Couldn't create the keystroke event."
        }
    }
}

enum KeystrokeInjector {
    static func isAccessibilityTrusted() -> Bool { AXIsProcessTrusted() }

    /// Types the UTF-8 bytes into whatever has keyboard focus, then presses Return. Takes `Data` so the
    /// caller can hold the plaintext as a zero-able buffer. Blocking — call off the main thread.
    static func typeAndReturn(_ passwordBytes: Data) throws {
        guard isAccessibilityTrusted() else { throw KeystrokeError.accessibilityNotGranted }
        guard let text = String(data: passwordBytes, encoding: .utf8) else { throw KeystrokeError.eventCreationFailed }
        let source = CGEventSource(stateID: .hidSystemState)
        try clearFocusedField(source: source)
        try postUnicodeText(text, source: source)
        try postReturn(source: source)
    }

    /// Wipes anything already in the focused field so a stray keypress isn't prepended: ⌘→ to the end,
    /// then ⌘⌫ back to the start. Positional keys, so layout-independent.
    private static func clearFocusedField(source: CGEventSource?) throws {
        try postKey(0x7C, flags: .maskCommand, source: source)  // right arrow
        try postKey(0x33, flags: .maskCommand, source: source)  // delete
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags = [], source: CGEventSource?) throws {
        let command: CGKeyCode = 0x37
        let usesCommand = flags.contains(.maskCommand)
        if usesCommand {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: true) else {
                throw KeystrokeError.eventCreationFailed
            }
            down.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.012)
        }
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            throw KeystrokeError.eventCreationFailed
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.012)
        keyUp.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.012)
        if usesCommand {
            guard let up = CGEvent(keyboardEventSource: source, virtualKey: command, keyDown: false) else {
                throw KeystrokeError.eventCreationFailed
            }
            up.flags = []
            up.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.012)
        }
    }

    private static let maximumUnicodeBatchLength = 20
    private static let unicodeEventInterval: TimeInterval = 0.004

    /// Posts the password in small UTF-16 batches, splitting only between surrogate pairs.
    private static func postUnicodeText(_ text: String, source: CGEventSource?) throws {
        let utf16 = Array(text.utf16)
        try utf16.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            while start < buffer.count {
                var end = min(start + maximumUnicodeBatchLength, buffer.count)
                if end < buffer.count, (0xD800...0xDBFF).contains(buffer[end - 1]) { end -= 1 }
                try postUnicode(base.advanced(by: start), length: end - start, source: source)
                start = end
            }
        }
    }

    private static func postUnicode(_ unicode: UnsafePointer<UInt16>, length: Int, source: CGEventSource?) throws {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            throw KeystrokeError.eventCreationFailed
        }
        keyDown.keyboardSetUnicodeString(stringLength: length, unicodeString: unicode)
        keyUp.keyboardSetUnicodeString(stringLength: length, unicodeString: unicode)
        keyDown.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: unicodeEventInterval)
        keyUp.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: unicodeEventInterval)
    }

    private static func postReturn(source: CGEventSource?) throws {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: false) else {
            throw KeystrokeError.eventCreationFailed
        }
        keyDown.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.012)
        keyUp.post(tap: .cghidEventTap)
    }
}
