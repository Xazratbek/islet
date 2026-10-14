import AVFoundation
import Observation
import SwiftUI

/// Face ID enrollment inside the island: the camera captures real face embeddings (via the ArcFace
/// pipeline) as you move your head, and stores them encrypted in `FaceEnrollmentStore`. This is the
/// enrollment that the lock-screen `FaceUnlockCoordinator` later matches against.
@MainActor
@Observable
final class FaceSetupModel {
    enum Step: Equatable {
        case intro
        case scanning
        case done
        case cameraDenied
        case sessionLocked   // couldn't unlock the Keychain session (Touch ID cancelled)
        case failed          // couldn't capture enough good samples
    }

    static let tickCount = 72
    private let maxSamples = 16
    private let minSamples = 6

    private(set) var step: Step = .intro
    private(set) var ticks = [Bool](repeating: false, count: FaceSetupModel.tickCount)
    private(set) var faceFound = false

    @ObservationIgnored let camera = CameraManager()
    @ObservationIgnored private let pipeline = FaceRecognitionPipeline()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var lastCapture = Date.distantPast
    @ObservationIgnored private var captured = 0
    @ObservationIgnored private var scanStart = Date()
    @ObservationIgnored private var lastFrameID: UInt64?

    var progress: Double { Double(captured) / Double(maxSamples) }

    func prepare() async {
        // The face template is stored encrypted under the session key — authorize it first.
        if !SecureCredentialManager.isSessionUnlocked {
            do {
                try await SecureCredentialManager.unlockSession(reason: "Set up Face ID in Islet")
            } catch {
                step = .sessionLocked
                return
            }
            FaceEnrollmentStore.shared.reloadIfUnlocked()
        }
        await camera.start()
        guard camera.permission == .granted, camera.errorMessage == nil else {
            step = .cameraDenied
            return
        }
        startScan()
    }

    func startScan() {
        ticks = [Bool](repeating: false, count: Self.tickCount)
        captured = 0
        lastCapture = .distantPast
        scanStart = Date()
        step = .scanning
        loop?.cancel()
        loop = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        while !Task.isCancelled, step == .scanning {
            if let frame = camera.currentFrame, frame.id != lastFrameID {
                lastFrameID = frame.id
                let pipeline = self.pipeline
                let result = await Task.detached { try? pipeline.recognize(in: frame.image) }.value
                handle(result)
            }
            // Patient person who has clearly moved around but can't fill the ring still finishes.
            if captured >= minSamples, Date().timeIntervalSince(scanStart) > 22 { complete() }
            try? await Task.sleep(nanoseconds: 90_000_000)
        }
    }

    private func handle(_ result: FaceRecognitionResult?) {
        let found = result != nil
        if faceFound != found { faceFound = found }
        guard let result, step == .scanning else { return }
        // Space captures out so the user moves between them (pose diversity improves recognition).
        guard Date().timeIntervalSince(lastCapture) >= 0.3 else { return }
        lastCapture = Date()
        // `addSample` dedupes near-identical samples, so a still face won't pad the template.
        let added = (try? FaceEnrollmentStore.shared.addSample(
            name: "Primary", embedding: result.embedding, embedder: pipeline.embedder,
            pose: nil, quality: result.quality
        )) ?? false
        if added {
            captured = min(captured + 1, maxSamples)
            lightRing()
        }
        if captured >= maxSamples { complete() }
    }

    private func lightRing() {
        let filled = Int((Double(Self.tickCount) * progress).rounded())
        var updated = ticks
        for i in 0..<min(filled, Self.tickCount) { updated[i] = true }
        if updated != ticks { withAnimation(.easeOut(duration: 0.25)) { ticks = updated } }
    }

    private func complete() {
        guard step == .scanning else { return }
        loop?.cancel()
        guard captured >= minSamples else { step = .failed; return }
        withAnimation(.easeOut(duration: 0.3)) { ticks = [Bool](repeating: true, count: Self.tickCount) }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        AppSettings.shared.faceScanEnrolled = true
        step = .done
    }

    func shutdown() {
        loop?.cancel()
        loop = nil
        camera.stop()
    }
}

/// Face ID-style enrollment inside the island: mirrored camera in a circle, a ring of ticks that
/// fill green as the pipeline captures your face from different angles.
struct FaceSetupView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout
    @State private var setup = FaceSetupModel()

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.state.notchSize.height + 14)
            ring
                .frame(height: 238)
            captions
                .padding(.top, 12)
                .padding(.horizontal, 30)
            Spacer(minLength: 10)
            buttons
                .padding(.bottom, 24)
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .onDisappear { setup.shutdown() }
    }

    private var ring: some View {
        let isScanning = setup.step == .scanning
        let isComplete = setup.step == .done
        let showGlyph = setup.step == .intro || setup.step == .cameraDenied
            || setup.step == .sessionLocked || setup.step == .failed

        return ZStack {
            ForEach(0..<FaceSetupModel.tickCount, id: \.self) { index in
                Capsule()
                    .fill(setup.ticks[index] ? Color.green : Color.white.opacity(0.22))
                    .frame(width: 3, height: setup.ticks[index] ? 16 : 11)
                    .offset(y: -108)
                    .rotationEffect(.degrees(Double(index) / Double(FaceSetupModel.tickCount) * 360 + 90))
                    .shadow(color: setup.ticks[index] ? .green.opacity(0.6) : .clear, radius: 3)
            }

            Group {
                if showGlyph {
                    Circle().fill(.white.opacity(0.06))
                } else {
                    FaceCameraPreview(session: setup.camera.session)
                }
            }
            .frame(width: 176, height: 176)
            .clipShape(Circle())
            .overlay { Circle().stroke(.white.opacity(0.12), lineWidth: 1) }
            .opacity(isScanning ? 1 : 0.35)
            .blur(radius: isScanning ? 0 : 6)

            if showGlyph {
                Image(systemName: setup.step == .cameraDenied ? "video.slash.fill"
                    : (setup.step == .sessionLocked ? "lock.fill"
                    : (setup.step == .failed ? "arrow.clockwise" : "faceid")))
                    .font(.system(size: 60, weight: .regular))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, options: .repeating, isActive: setup.step == .intro)
            }
            if isComplete {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 62, weight: .medium))
                    .foregroundStyle(.white, .green)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.75), value: setup.step)
    }

    private var captions: some View {
        let (title, subtitle) = texts
        return VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 15.5, weight: .semibold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .id(title)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: title)
    }

    private var texts: (String, String) {
        switch setup.step {
        case .intro:
            ("Set Up Face ID", "Position your face in the frame, then move your head slowly in a circle.")
        case .scanning:
            setup.faceFound
                ? ("Move your head slowly", "Keep moving until the whole circle turns green.")
                : ("Position your face", "Look at the camera so your face fills the circle.")
        case .done:
            ("Face ID is now set up", "Turn on Face Unlock in settings, then Islet can unlock your Mac when it sees your face on the lock screen.")
        case .cameraDenied:
            ("Camera access needed", "Allow Islet to use the camera in System Settings → Privacy & Security.")
        case .sessionLocked:
            ("Touch ID needed", "Islet stores your face securely with Touch ID. Try again and approve the Touch ID prompt.")
        case .failed:
            ("Couldn't finish the scan", "Make sure your face is well lit and fills the circle, then try again.")
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 12) {
            switch setup.step {
            case .intro:
                FaceSetupButton("Cancel", tint: .white.opacity(0.14)) { close() }
                FaceSetupButton("Get Started", tint: .blue, wide: true) { Task { await setup.prepare() } }
            case .scanning:
                FaceSetupButton("Cancel", tint: .white.opacity(0.14)) { close() }
            case .done:
                FaceSetupButton("Done", tint: .green, wide: true) { close() }
            case .cameraDenied:
                FaceSetupButton("Cancel", tint: .white.opacity(0.14)) { close() }
                FaceSetupButton("Open Settings", tint: .blue, wide: true) { Permissions.open(.camera) }
            case .sessionLocked, .failed:
                FaceSetupButton("Cancel", tint: .white.opacity(0.14)) { close() }
                FaceSetupButton("Try Again", tint: .blue, wide: true) { Task { await setup.prepare() } }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 26)
    }

    private func close() {
        setup.shutdown()
        model.state.endFaceSetup()
    }
}

/// Rounded, iOS-style button used in Face ID setup.
private struct FaceSetupButton: View {
    let title: String
    let tint: Color
    var wide = false
    let action: () -> Void
    @State private var isHovering = false

    init(_ title: String, tint: Color, wide: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.tint = tint
        self.wide = wide
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(height: 34)
                .padding(.horizontal, wide ? 0 : 20)
                .background(Capsule().fill(tint.opacity(isHovering ? 0.85 : 1)))
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { isHovering = $0 }
    }
}

// MARK: - Unlock animation (shown on the lock screen during a real face-unlock, and after unlock)

/// Face glyph that scans, then morphs into a checkmark (shown under the notch).
struct UnlockScanView: View {
    @Environment(AppModel.self) private var model
    let phase: UnlockPhase
    let layout: IslandLayout
    @State private var sweep = false

    var body: some View {
        let recognized = phase == .recognized
        VStack(spacing: 0) {
            Color.clear.frame(height: model.state.notchSize.height)
            ZStack {
                Image(systemName: recognized ? "checkmark" : "faceid")
                    .font(.system(size: recognized ? 34 : 44, weight: recognized ? .semibold : .regular))
                    .foregroundStyle(recognized ? Color.green : Color.white)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.bounce, value: recognized)

                if !recognized {
                    LinearGradient(colors: [.clear, .white.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(width: 56, height: 14)
                        .blur(radius: 3)
                        .offset(y: sweep ? 24 : -24)
                        .blendMode(.plusLighter)
                        .mask { Image(systemName: "faceid").font(.system(size: 44)) }
                        .onAppear {
                            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { sweep = true }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 8)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: phase)
    }
}

/// The lock opening beside the notch.
struct UnlockOpenView: View {
    let layout: IslandLayout
    @State private var isOpen = false

    var body: some View {
        CompactRow(layout: layout) {
            Image(systemName: isOpen ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
        } trailing: {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white, .green)
                .opacity(isOpen ? 1 : 0)
                .scaleEffect(isOpen ? 1 : 0.5)
        }
        .task {
            try? await Task.sleep(for: .milliseconds(180))
            withAnimation(.spring(response: 0.38, dampingFraction: 0.6)) { isOpen = true }
        }
    }
}
