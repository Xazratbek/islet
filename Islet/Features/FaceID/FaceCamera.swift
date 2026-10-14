import AppKit
import AVFoundation
import SwiftUI
import Vision

/// One analysed camera frame. `nose` is where the nose sits inside the face box relative to its
/// centre (Vision coordinates, y up) — it moves smoothly as the head turns.
struct FacePoseSample: Sendable {
    let found: Bool
    let nose: CGPoint
}

/// Front camera + Vision face landmarks at ~15 fps, on a private queue. Only face *presence and
/// pose* are computed for the animations; nothing is stored or compared, so this is not authentication.
final class FaceCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    var onSample: (@Sendable (FacePoseSample) -> Void)?

    private let queue = DispatchQueue(label: "uz.xazratbek.Islet.facecamera", qos: .userInitiated)
    private let sequenceHandler = VNSequenceRequestHandler()
    private var isConfigured = false
    private var lastAnalysis = Date.distantPast

    func start() {
        queue.async { [self] in
            if !isConfigured { configure() }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure() {
        isConfigured = true
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .medium
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastAnalysis) >= 1.0 / 15,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastAnalysis = now

        let request = VNDetectFaceLandmarksRequest()
        try? sequenceHandler.perform([request], on: pixelBuffer, orientation: .up)
        guard let face = request.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }),
              face.boundingBox.width > 0.1 else {
            onSample?(FacePoseSample(found: false, nose: .zero))
            return
        }
        var nose = CGPoint.zero
        if let points = face.landmarks?.nose?.normalizedPoints, !points.isEmpty {
            nose = CGPoint(
                x: points.map(\.x).reduce(0, +) / CGFloat(points.count) - 0.5,
                y: points.map(\.y).reduce(0, +) / CGFloat(points.count) - 0.5
            )
        }
        onSample?(FacePoseSample(found: true, nose: nose))
    }
}

/// Mirrored live preview of a `FaceCamera` session.
struct FaceCameraPreview: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> PreviewView {
        PreviewView(session: session)
    }

    func updateNSView(_ nsView: PreviewView, context: Context) {}

    final class PreviewView: NSView {
        private let previewLayer: AVCaptureVideoPreviewLayer

        init(session: AVCaptureSession) {
            previewLayer = AVCaptureVideoPreviewLayer(session: session)
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            previewLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(previewLayer)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            // Mirror the preview like a selfie / iPhone Face ID. A layer transform is reliable
            // regardless of whether the capture connection supports mirroring.
            previewLayer.frame = bounds
            previewLayer.setAffineTransform(CGAffineTransform(scaleX: -1, y: 1))
        }
    }
}
