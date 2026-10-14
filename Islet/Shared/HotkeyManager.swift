import AppKit
import Carbon.HIToolbox

/// System-wide shortcuts (Carbon hot keys work while other apps are active):
/// • toggles the island, and
/// • raises/lowers the keyboard backlight — notch MacBooks (2021+) have no backlight
///   keys on the function row, so the island provides its own combo.
@MainActor
final class HotkeyManager {
    var action: (() -> Void)?
    var keyboardBrightnessUp: (() -> Void)?
    var keyboardBrightnessDown: (() -> Void)?

    private enum Slot: UInt32 { case toggle = 1, kbUp = 2, kbDown = 3 }
    private var hotKeys: [Slot: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    func apply(_ choice: HotkeyChoice) {
        installHandlerIfNeeded()
        register(.toggle, combo: Self.combo(for: choice))
        // Fixed, collision-free defaults for the keyboard backlight.
        register(.kbUp, combo: (UInt32(kVK_ANSI_RightBracket), UInt32(controlKey | optionKey)))
        register(.kbDown, combo: (UInt32(kVK_ANSI_LeftBracket), UInt32(controlKey | optionKey)))
    }

    private func register(_ slot: Slot, combo: (key: UInt32, modifiers: UInt32)?) {
        if let existing = hotKeys[slot] { UnregisterEventHotKey(existing); hotKeys[slot] = nil }
        guard let combo else { return }
        let id = EventHotKeyID(signature: OSType(0x4953_4C54), id: slot.rawValue)  // "ISLT"
        var ref: EventHotKeyRef?
        RegisterEventHotKey(combo.key, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        hotKeys[slot] = ref
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return noErr }
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let manager = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { manager.dispatch(hkID.id) }
            }
            return noErr
        }, 1, &spec, context, &handler)
    }

    private func dispatch(_ id: UInt32) {
        switch Slot(rawValue: id) {
        case .toggle: action?()
        case .kbUp: keyboardBrightnessUp?()
        case .kbDown: keyboardBrightnessDown?()
        case .none: break
        }
    }

    private static func combo(for choice: HotkeyChoice) -> (key: UInt32, modifiers: UInt32)? {
        switch choice {
        case .off: nil
        case .controlOptionI: (UInt32(kVK_ANSI_I), UInt32(controlKey | optionKey))
        case .optionCommandI: (UInt32(kVK_ANSI_I), UInt32(optionKey | cmdKey))
        case .controlOptionSpace: (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        }
    }
}
