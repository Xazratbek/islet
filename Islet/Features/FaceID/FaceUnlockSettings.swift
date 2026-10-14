import Foundation
import Observation

/// What can prompt a face-unlock scan on the lock screen.
enum UnlockTrigger: String, CaseIterable, Identifiable {
    case onWake   // display turned back on (lid open / wake / screensaver stop)
    case onLock   // screen just became locked
    var id: String { rawValue }
    var title: String { self == .onWake ? "On wake" : "On lock" }
}

/// Face-unlock configuration, backed by UserDefaults (write-through in `didSet`). Kept separate from
/// the main `AppSettings` because it carries the security-sensitive unlock knobs. Property names and
/// defaults mirror jonnyoo/glance's `GlanceSettings` so the ported recognition/liveness engine lines up.
@Observable
@MainActor
final class FaceUnlockSettings {
    static let shared = FaceUnlockSettings()

    @ObservationIgnored private let defaults = UserDefaults.standard
    private enum Key {
        static let enabled = "FaceUnlock.enabled"
        static let matchThreshold = "FaceUnlock.matchThreshold"
        static let livenessChecksEnabled = "FaceUnlock.livenessChecksEnabled"
        static let livenessMode = "FaceUnlock.livenessMode"
        static let minimumFaceWidth = "FaceUnlock.minimumFaceWidth"
        static let faceDetectionSeconds = "FaceUnlock.faceDetectionSeconds"
        static let triggers = "FaceUnlock.triggers"
        static let showUnlockAnimation = "FaceUnlock.showUnlockAnimation"
        static let autoRetryOnce = "FaceUnlock.autoRetryOnce"
        static let originalStyle = "FaceUnlock.originalStyle"
    }

    /// Master switch for the whole face-unlock feature.
    var isFaceUnlockEnabled: Bool { didSet { defaults.set(isFaceUnlockEnabled, forKey: Key.enabled) } }
    /// Cosine-similarity gate; higher = stricter. 0.66 matches glance's "Standard".
    var matchThreshold: Float { didSet { defaults.set(matchThreshold, forKey: Key.matchThreshold) } }
    /// When off, recognition alone decides (a photo of the user would pass) — keep on.
    var livenessChecksEnabled: Bool { didSet { defaults.set(livenessChecksEnabled, forKey: Key.livenessChecksEnabled) } }
    var livenessMode: LivenessMode { didSet { defaults.set(livenessMode.rawValue, forKey: Key.livenessMode) } }
    /// Smallest acceptable face width (fraction of frame). Mirrored into the pipeline's nonisolated static.
    var minimumFaceWidth: Float {
        didSet {
            defaults.set(minimumFaceWidth, forKey: Key.minimumFaceWidth)
            FaceRecognitionPipeline.minimumProminentFaceWidth = minimumFaceWidth
        }
    }
    /// How long each scan cycle looks for a face before giving up.
    var faceDetectionSeconds: Int { didSet { defaults.set(faceDetectionSeconds, forKey: Key.faceDetectionSeconds) } }
    var unlockTriggers: Set<UnlockTrigger> {
        didSet {
            if unlockTriggers.isEmpty { unlockTriggers = oldValue.isEmpty ? [.onWake, .onLock] : oldValue }
            defaults.set(unlockTriggers.map(\.rawValue), forKey: Key.triggers)
        }
    }
    var showUnlockAnimation: Bool { didSet { defaults.set(showUnlockAnimation, forKey: Key.showUnlockAnimation) } }
    var autoRetryOnce: Bool { didSet { defaults.set(autoRetryOnce, forKey: Key.autoRetryOnce) } }
    /// true = the full video animation (face → orb → ring → checkmark); false = the minimal lock pill.
    var originalStyle: Bool { didSet { defaults.set(originalStyle, forKey: Key.originalStyle) } }

    private init() {
        isFaceUnlockEnabled = defaults.object(forKey: Key.enabled) as? Bool ?? false
        matchThreshold = defaults.object(forKey: Key.matchThreshold) as? Float ?? 0.66
        livenessChecksEnabled = defaults.object(forKey: Key.livenessChecksEnabled) as? Bool ?? true
        livenessMode = defaults.string(forKey: Key.livenessMode).flatMap(LivenessMode.init(rawValue:)) ?? .light
        minimumFaceWidth = defaults.object(forKey: Key.minimumFaceWidth) as? Float ?? 0.21
        faceDetectionSeconds = (defaults.object(forKey: Key.faceDetectionSeconds) as? Int).map { min(max($0, 3), 10) } ?? 5
        let stored = (defaults.array(forKey: Key.triggers) as? [String])?.compactMap(UnlockTrigger.init(rawValue:))
        unlockTriggers = stored.map(Set.init).flatMap { $0.isEmpty ? nil : $0 } ?? [.onWake, .onLock]
        showUnlockAnimation = defaults.object(forKey: Key.showUnlockAnimation) as? Bool ?? true
        autoRetryOnce = defaults.object(forKey: Key.autoRetryOnce) as? Bool ?? true
        originalStyle = defaults.object(forKey: Key.originalStyle) as? Bool ?? true
        FaceRecognitionPipeline.minimumProminentFaceWidth = minimumFaceWidth
    }
}
