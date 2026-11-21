import AppKit
import ApplicationServices

/// Puts dictated text into the frontmost app by pasting it (⌘V), which works in native, web,
/// Electron and terminal apps alike, then puts the previous clipboard back. Every write is tagged
/// transient so clipboard managers, including Islet's own history, skip it. Needs Accessibility.
@MainActor
enum TextInserter {
    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func insert(_ text: String, restoreClipboard: Bool) async {
        guard !text.isEmpty else { return }
        await waitForModifiersReleased()
        let pasteboard = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(pasteboard) : []

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: transient)
        let ours = pasteboard.changeCount
        postPaste()

        guard restoreClipboard else { return }
        // Give the target app time to read the pasteboard before restoring it.
        try? await Task.sleep(for: .milliseconds(600))
        guard pasteboard.changeCount == ours else { return }
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        for item in saved { item.setData(Data(), forType: transient) }
        pasteboard.writeObjects(saved)
    }

    /// Deep copy of every item and type, so images and files come back too.
    private static func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    /// ⌘V while the dictation key (⌥/⌘/fn) is still down would become a different shortcut
    /// (⌥⌘V moves files in Finder), so wait for the hand to come off the keyboard.
    private static func waitForModifiersReleased() async {
        let held: CGEventFlags = [.maskAlternate, .maskCommand, .maskSecondaryFn, .maskControl, .maskShift]
        for _ in 0..<40 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func postPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyV: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
