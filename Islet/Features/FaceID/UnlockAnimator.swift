import AppKit

/// Plays the iPhone-style unlock sequence in the island right after macOS unlocks:
/// face glyph scan → checkmark → the lock opens beside the notch. With the camera option on,
/// the scan waits for Vision to see a face. The Mac is already unlocked (password/Touch ID) by then —
/// this is an animation, not authentication.
@MainActor
final class UnlockAnimator {
    private unowned let model: AppModel
    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        observers.append(center.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.play() }
        })
    }

    func play() {
        guard model.settings.unlockAnimation else { return }
        // When real face-unlock is on, the FaceUnlockCoordinator already showed the scan BEFORE the
        // unlock — don't replay a decorative scan afterwards (that was the "simulation" complaint).
        guard !FaceUnlockSettings.shared.isFaceUnlockEnabled else { return }
        task?.cancel()
        task = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        let state = model.state
        let settings = model.settings

        // Only run the real face scan when the user actually set it up and granted the camera.
        let usesFace = settings.faceScanEnrolled && settings.faceScanCamera && Permissions.cameraStatus == .authorized
        guard usesFace else {
            // No Face ID: just a simple lock opening beside the notch — no fake "recognized" check.
            state.present(.unlock(.unlocked))
            return
        }

        state.present(.unlock(.scanning))
        let started = Date()
        let recognized = await Self.detectFace(timeout: 3.0)
        // Keep the scan visible long enough to read as a scan.
        let remaining = 0.8 - Date().timeIntervalSince(started)
        if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        guard !Task.isCancelled else { return }

        if recognized {
            state.present(.unlock(.recognized))
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled else { return }
        }
        state.present(.unlock(.unlocked))
    }

    /// Resolves true as soon as the camera sees a face, false after `timeout`.
    private static func detectFace(timeout: TimeInterval) async -> Bool {
        let camera = FaceCamera()
        defer { camera.stop() }
        return await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            camera.onSample = { sample in
                if sample.found { once.resume(true) }
            }
            camera.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.resume(false) }
        }
    }
}

/// Resumes a continuation exactly once from any thread.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let lock = NSLock()

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Bool) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
