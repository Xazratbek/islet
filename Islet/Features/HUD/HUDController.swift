import AppKit

/// Turns volume/brightness/backlight key presses into island HUDs. With "Replace system HUD"
/// on, keys are intercepted and applied here; otherwise volume changes are mirrored passively.
@MainActor
final class HUDController {
    private let model: AppModel
    private let tap = MediaKeyTap()
    private let brightness = BrightnessService()
    private let coarseStep: Float = 1 / 16
    private let fineStep: Float = 1 / 64

    init(model: AppModel) {
        self.model = model
        tap.handler = { [weak self] key, isKeyDown, modifiers in
            self?.handle(key, isKeyDown: isKeyDown, modifiers: modifiers) ?? false
        }
        model.audio.onVolumeChange = { [weak self] volume, muted in
            guard let self, !self.tap.isRunning else { return }
            self.show(HUDActivity(kind: .volume, value: Double(volume), isMuted: muted))
        }
    }

    var isIntercepting: Bool { tap.isRunning }

    func refresh() {
        let settings = model.settings
        guard settings.hudEnabled && settings.replaceSystemHUD else {
            tap.stop()
            accessibilityWaitTimer?.invalidate()
            accessibilityWaitTimer = nil
            IsletLog.write("hud", "refresh: disabled (hudEnabled=\(settings.hudEnabled) replace=\(settings.replaceSystemHUD))")
            return
        }
        if tap.start() {
            IsletLog.write("hud", "refresh: key tap RUNNING (intercepting system HUD)")
            accessibilityWaitTimer?.invalidate()
            accessibilityWaitTimer = nil
        } else if accessibilityWaitTimer == nil {
            IsletLog.write("hud", "refresh: tap.start() failed (Accessibility=\(AXIsProcessTrusted())); will retry")
            // Accessibility is usually granted while the app runs; start as soon as it is.
            accessibilityWaitTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    private var accessibilityWaitTimer: Timer?

    private func handle(_ key: MediaKeyTap.Key, isKeyDown: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        let settings = model.settings
        guard settings.hudEnabled, settings.replaceSystemHUD else { return false }
        // Option alone opens the matching System Settings pane — leave that to macOS.
        if modifiers.contains(.option) && !modifiers.contains(.shift) { return false }
        guard isKeyDown else { return true }

        let step = modifiers.contains([.option, .shift]) ? fineStep : coarseStep
        let audio = model.audio
        IsletLog.write("hud", "key \(key) down → handled in island")

        switch key {
        case .volumeUp, .volumeDown:
            let delta = key == .volumeUp ? step : -step
            let base = audio.isMuted && key == .volumeUp ? 0 : audio.volume
            audio.setVolume(quantize(base + delta, step: step))
            if audio.volume <= 0 { audio.setMuted(true) }
            show(HUDActivity(kind: .volume, value: Double(audio.volume), isMuted: audio.isMuted))
        case .mute:
            audio.setMuted(!audio.isMuted)
            show(HUDActivity(kind: .volume, value: Double(audio.volume), isMuted: audio.isMuted))
        case .brightnessUp, .brightnessDown:
            guard let current = brightness.displayBrightness else { return false }
            let delta = key == .brightnessUp ? step : -step
            let value = quantize(current + delta, step: step)
            brightness.setDisplayBrightness(value)
            show(HUDActivity(kind: .brightness, value: Double(value)))
        case .keyboardUp, .keyboardDown:
            guard let current = brightness.keyboardBrightness else { return false }
            let delta = key == .keyboardUp ? step : -step
            let value = quantize(current + delta, step: step)
            brightness.setKeyboardBrightness(value)
            show(HUDActivity(kind: .keyboard, value: Double(value)))
        }
        return true
    }

    /// Keyboard-backlight control from the global shortcut (⌃⌥] / ⌃⌥[), since notch
    /// MacBooks have no backlight keys on the function row.
    func adjustKeyboardBrightness(up: Bool) {
        guard let current = brightness.keyboardBrightness else {
            IsletLog.write("hud", "keyboard brightness unavailable on this Mac")
            return
        }
        let value = quantize(current + (up ? coarseStep : -coarseStep), step: coarseStep)
        brightness.setKeyboardBrightness(value)
        show(HUDActivity(kind: .keyboard, value: Double(value)))
    }

    /// Scroll-on-island volume control.
    func adjustVolume(by delta: Float) {
        let audio = model.audio
        let base = audio.isMuted && delta > 0 ? 0 : audio.volume
        let value = min(max(base + delta, 0), 1)
        audio.setVolume(value)
        audio.setMuted(value <= 0)
        show(HUDActivity(kind: .volume, value: Double(value), isMuted: value <= 0))
    }

    private func quantize(_ value: Float, step: Float) -> Float {
        min(max((value / step).rounded() * step, 0), 1)
    }

    private func show(_ activity: HUDActivity) {
        let settings = model.settings
        guard settings.hudEnabled else { return }
        if settings.hideHUDDuringFocus && model.focus.isActive { return }
        model.state.present(.hud(activity))
    }
}
