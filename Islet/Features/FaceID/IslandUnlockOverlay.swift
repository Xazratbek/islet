import Foundation

/// Drives the island's Face ID scanner on the SkyLight lock-screen window on behalf of the
/// `FaceUnlockCoordinator`, by presenting the `.unlock(...)` activity phases.
@MainActor
final class IslandUnlockOverlay: FaceUnlockOverlay {
    private let state: NotchStateManager
    private var visible = false

    init(state: NotchStateManager) { self.state = state }

    var isScanningVisible: Bool { visible }

    func beginScanning() {
        visible = true
        state.present(.unlock(.scanning))
    }

    func finishScan(success: Bool) {
        guard success else { dismissUnlock(); return }
        state.present(.unlock(.recognized))
        if FaceUnlockSettings.shared.originalStyle {
            // The video plays once and holds on the checkmark; it stays until the screen unlocks and
            // the coordinator disarms. Transitioning to another phase would remount the player and
            // replay the clip.
            visible = false
        } else {
            // Minimal style: follow the checkmark glyph with the lock-opening pill.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                self?.state.present(.unlock(.unlocked))
                self?.visible = false
            }
        }
    }

    func disarmScan() { dismissUnlock() }

    private func dismissUnlock() {
        visible = false
        state.dismiss { activity in
            if case .unlock = activity { return true }
            return false
        }
    }
}
