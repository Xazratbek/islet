import Foundation

/// The glue between recognition and the actual unlock: reads the stored password and types it into
/// the lock screen's secure field. Only ever called after the camera has recognized the enrolled user.
enum FaceUnlockService {
    /// Runs the blocking keystroke injection off the main thread. The plaintext buffer is zeroed
    /// immediately after use.
    static func injectStoredPassword(requireAuthoritativeLock: Bool) async {
        if requireAuthoritativeLock, !LockMonitor.isScreenActuallyLocked() { return }
        await Task.detached(priority: .userInitiated) {
            do {
                var bytes = try SecureCredentialManager.readPassword()
                defer { if !bytes.isEmpty { bytes.resetBytes(in: 0..<bytes.count) } }
                try KeystrokeInjector.typeAndReturn(bytes)
                IsletLog.write("faceid", "password injected (unlock attempt)")
            } catch {
                IsletLog.write("faceid", "injection failed: \(error.localizedDescription)")
            }
        }.value
    }
}

/// How the coordinator drives the on-screen scan UI (implemented by the island on the SkyLight
/// lock-screen window). Kept abstract so the recognition logic doesn't depend on view internals.
@MainActor
protocol FaceUnlockOverlay: AnyObject {
    /// Show the Face ID scanner (rotating ring) on the lock screen.
    func beginScanning()
    /// Resolve the scan: green checkmark on success, shake/×on failure, then collapse.
    func finishScan(success: Bool)
    /// Hide everything (lock ended, or feature disarmed).
    func disarmScan()
    /// Whether the scanner is currently shown.
    var isScanningVisible: Bool { get }
}
