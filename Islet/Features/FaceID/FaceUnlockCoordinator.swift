import Foundation
import CoreGraphics
import Observation

/// Connects face recognition to the real unlock path, on the lock screen. Off by default; the user
/// opts in after enrolling a face and storing their password. Adapted from jonnyoo/glance (MIT).
///
/// Flow: on wake-while-locked → show the scanner on the SkyLight lock-screen island → run the camera
/// → recognize + liveness-check → on a confirmed match, type the stored password to unlock.
///
/// Known limitation (same as glance): liveness defeats a photo but not a replayed video; a successful
/// spoof types the real password. This is a convenience feature for the owner's own Mac.
@Observable
@MainActor
final class FaceUnlockCoordinator {
    let lockMonitor = LockMonitor()
    let camera = CameraManager()
    let pipeline = FaceRecognitionPipeline()

    /// Set by AppModel — the island's lock-screen scanner UI.
    @ObservationIgnored weak var overlay: FaceUnlockOverlay?

    private(set) var statusMessage = "Idle"

    private var settings: FaceUnlockSettings { .shared }
    private var scanWindowDuration: TimeInterval { TimeInterval(settings.faceDetectionSeconds) }
    /// A wake often catches the owner still looking away; require a sustained non-match before failing.
    private let wrongFaceGraceDuration: Duration = .seconds(2)

    private var hasArmedForCurrentLock = false
    private var hasAutoRetriedForCurrentLock = false
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var lastArmedAt: ContinuousClock.Instant?
    /// One lid-open fires several wake signals; anything within this window is the same wake.
    private let rearmDebounce: Duration = .seconds(2)
    private var autoRetryTask: Task<Void, Never>?
    private let headlessRetryDelay: Duration = .seconds(1)

    init() {
        observeLockAndWakeEvents()
    }

    // MARK: - Event observation

    private func observeLockAndWakeEvents() {
        withObservationTracking {
            _ = lockMonitor.isScreenLocked
            _ = lockMonitor.wakeEventCount
            _ = lockMonitor.isSleeping
            _ = lockMonitor.eventCount
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observeLockAndWakeEvents()
                // CGSession's reported state can lag the true state right after wake.
                try? await Task.sleep(nanoseconds: 300_000_000)
                self?.evaluateTrigger()
            }
        }
    }

    private func evaluateTrigger() {
        guard LockMonitor.isScreenActuallyLocked() else {
            hasArmedForCurrentLock = false
            hasAutoRetriedForCurrentLock = false
            disarm()
            return
        }
        guard !lockMonitor.isSleeping else { return }

        if lockMonitor.lastEvent == .wake, !isWithinRecentArmBurst {
            hasArmedForCurrentLock = false
        }

        guard settings.isFaceUnlockEnabled, !hasArmedForCurrentLock else { return }
        guard let signal = requiredTrigger(for: lockMonitor.lastEvent), settings.unlockTriggers.contains(signal) else { return }

        guard SecureCredentialManager.isSessionUnlocked else {
            statusMessage = "Face unlock on, but session locked — authenticate once in Face ID settings."
            IsletLog.write("faceid", statusMessage)
            return
        }
        guard SecureCredentialManager.hasStoredPassword() else {
            statusMessage = "Face unlock on, but no password stored."
            return
        }
        guard !FaceEnrollmentStore.shared.activeIdentities.isEmpty else {
            statusMessage = "Face unlock on, but no face enrolled."
            return
        }

        hasArmedForCurrentLock = true
        lastArmedAt = .now
        IsletLog.write("faceid", "armed on \(signal.rawValue); starting scan")
        Task { [weak self] in
            // Brief buffer past the login window's entrance.
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.startScanCycle()
        }
    }

    private var isWithinRecentArmBurst: Bool {
        guard let lastArmedAt else { return false }
        return ContinuousClock.now - lastArmedAt < rearmDebounce
    }

    private func requiredTrigger(for event: LockEventKind?) -> UnlockTrigger? {
        switch event {
        case .wake: .onWake
        case .screenLocked: .onLock
        case .screenUnlocked, .willSleep, nil: nil
        }
    }

    private func disarm() {
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        autoRetryTask?.cancel()
        autoRetryTask = nil
        camera.stop()
        overlay?.disarmScan()
    }

    // MARK: - Scan cycle

    private func startScanCycle() {
        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        scanTask = Task { [weak self] in await self?.runScanCycle(generation: generation) }
    }

    private func runScanCycle(generation: Int) async {
        guard LockMonitor.isScreenActuallyLocked() else { return }

        await camera.start()
        guard generation == scanGeneration else { return }
        if let error = camera.errorMessage {
            statusMessage = error
            IsletLog.write("faceid", "camera error: \(error)")
            camera.stop()
            return
        }

        let showsUI = settings.showUnlockAnimation
        if showsUI { overlay?.beginScanning() }
        statusMessage = "Looking for your face…"

        let outcome = await observeScanWindow(deadline: Date().addingTimeInterval(scanWindowDuration))
        guard generation == scanGeneration else { return }
        camera.stop()

        switch outcome {
        case .matched:
            // The success animation + password injection already happened in observeScanWindow.
            IsletLog.write("faceid", "matched → unlocked")
        case .consistentlyWrongFace, .spoofSuspected, .noResolution:
            statusMessage = outcome.message
            IsletLog.write("faceid", "scan ended: \(outcome.message)")
            if showsUI { overlay?.finishScan(success: false) }
            scheduleAutoRetryIfEnabled(after: .seconds(2))
        }
    }

    private func scheduleAutoRetryIfEnabled(after delay: Duration) {
        guard settings.autoRetryOnce, !hasAutoRetriedForCurrentLock else { return }
        hasAutoRetriedForCurrentLock = true
        autoRetryTask?.cancel()
        autoRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard LockMonitor.isScreenActuallyLocked(), self.settings.isFaceUnlockEnabled else { return }
            self.startScanCycle()
        }
    }

    private enum ScanOutcome {
        case matched, consistentlyWrongFace, spoofSuspected, noResolution
        var message: String {
            switch self {
            case .matched: "Recognized."
            case .consistentlyWrongFace: "Face not recognized."
            case .spoofSuspected: "Couldn't confirm a live face."
            case .noResolution: "No face detected."
            }
        }
    }

    /// Recognition and liveness run per frame; unlock fires the moment a confirmed match lands.
    private func observeScanWindow(deadline: Date) async -> ScanOutcome {
        let livenessEnabled = settings.livenessChecksEnabled
        let liveness = LivenessAnalyzer()
        liveness.modeProvider = { FaceUnlockSettings.shared.livenessMode }
        let threshold = settings.matchThreshold

        var wrongFaceStartedAt: ContinuousClock.Instant?
        var readyMatch: ScoredIdentity?
        var livenessConfirmed = !livenessEnabled
        var lastFaceBoundingBox: CGRect?
        var lastProcessedFrameID: UInt64?

        while Date() < deadline, !Task.isCancelled {
            guard LockMonitor.isScreenActuallyLocked() else { return .noResolution }

            guard let frame = camera.currentFrame, frame.id != lastProcessedFrameID else {
                try? await Task.sleep(nanoseconds: 20_000_000)
                continue
            }
            lastProcessedFrameID = frame.id

            let pipeline = self.pipeline
            let previousBox = lastFaceBoundingBox
            let analysed = await Task.detached(priority: .userInitiated) { () -> (FaceRecognitionResult, LivenessFrame)? in
                guard let result = try? pipeline.recognize(in: frame.image, preferNear: previousBox) else { return nil }
                let faceCrop = CameraManager.renderCrop(from: frame, imageRect: result.face.boundingBox)
                return (result, LivenessFeatureExtractor.extract(from: result, frame: frame.image, faceCrop: faceCrop))
            }.value

            guard let (result, livenessFrame) = analysed else {
                wrongFaceStartedAt = nil
                lastFaceBoundingBox = nil
                try? await Task.sleep(nanoseconds: 20_000_000)
                continue
            }
            lastFaceBoundingBox = result.face.normalizedBoundingBox

            if livenessEnabled {
                let snapshot = liveness.observe(livenessFrame)
                switch snapshot.decision {
                case .denied: return .spoofSuspected
                case .confirmed: livenessConfirmed = true
                case .pending: break
                }
            }

            let scored = pipeline.score(result.embedding, against: FaceEnrollmentStore.shared.activeIdentities)
            if let matched = pipeline.bestMatch(in: scored, threshold: threshold) {
                wrongFaceStartedAt = nil
                readyMatch = matched
            } else {
                readyMatch = nil
                if wrongFaceStartedAt == nil { wrongFaceStartedAt = .now }
                if ContinuousClock.now - wrongFaceStartedAt! >= wrongFaceGraceDuration { return .consistentlyWrongFace }
            }

            if readyMatch != nil, livenessConfirmed {
                statusMessage = "Recognized — unlocking…"
                // Show the face → ring → checkmark animation FIRST, then type the password so the Mac
                // unlocks only after the checkmark lands (not mid-animation).
                overlay?.finishScan(success: true)
                if settings.showUnlockAnimation {
                    try? await Task.sleep(for: .seconds(1.4))
                }
                await FaceUnlockService.injectStoredPassword(requireAuthoritativeLock: true)
                return .matched
            }

            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return .noResolution
    }
}
