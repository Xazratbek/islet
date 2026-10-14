import AVFoundation
import SwiftUI

struct MirrorView: View {
    @State private var status = AVCaptureDevice.authorizationStatus(for: .video)

    var body: some View {
        HStack(spacing: 18) {
            Group {
                switch status {
                case .authorized:
                    CameraPreview()
                case .notDetermined:
                    placeholder(symbol: "camera.fill", text: "Camera access needed") {
                        Button("Allow Camera") {
                            Task { @MainActor in
                                _ = await Permissions.requestCamera()
                                status = AVCaptureDevice.authorizationStatus(for: .video)
                            }
                        }
                        .buttonStyle(IslandPillButtonStyle(tint: .blue))
                    }
                default:
                    placeholder(symbol: "video.slash.fill", text: "Camera access denied") {
                        Button("Open Settings") { Permissions.open(.camera) }
                            .buttonStyle(IslandPillButtonStyle())
                    }
                }
            }
            .frame(width: 210)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text("Mirror")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Check your look before a call. The camera turns off as soon as you leave this tab.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func placeholder<Action: View>(symbol: String, text: String, @ViewBuilder action: () -> Action) -> some View {
        ZStack {
            Color.white.opacity(0.06)
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.5))
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                action()
            }
        }
    }
}

private struct CameraPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.start()
        return view
    }

    func updateNSView(_ nsView: CameraPreviewView, context: Context) {}

    static func dismantleNSView(_ nsView: CameraPreviewView, coordinator: ()) {
        nsView.stop()
    }
}

final class CameraPreviewView: NSView {
    private let session = AVCaptureSession()
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let sessionQueue = DispatchQueue(label: "uz.xazratbek.Islet.camera")

    override init(frame frameRect: NSRect) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.backgroundColor = NSColor.black.cgColor
        previewLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(previewLayer)
    }

    convenience init() {
        self.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        CATransaction.commit()
    }

    func start() {
        let session = self.session
        sessionQueue.async { [weak self] in
            if session.inputs.isEmpty {
                session.beginConfiguration()
                session.sessionPreset = .high
                if let device = AVCaptureDevice.default(for: .video),
                   let input = try? AVCaptureDeviceInput(device: device),
                   session.canAddInput(input) {
                    session.addInput(input)
                }
                session.commitConfiguration()
            }
            session.startRunning()
            DispatchQueue.main.async { self?.needsLayout = true }
        }
    }

    func stop() {
        let session = self.session
        sessionQueue.async { session.stopRunning() }
    }
}
