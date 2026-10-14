import Accelerate
import CoreMedia
import Observation
import ScreenCaptureKit

/// Real music-reactive bars: captures system audio with ScreenCaptureKit (needs Screen & System
/// Audio Recording permission) and turns it into a few log-spaced frequency bands.
@MainActor
@Observable
final class AudioSpectrumService {
    /// 0…1 per band; empty while not capturing (views fall back to the simulated bars).
    private(set) var levels: [Float] = []

    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var analyzer: SpectrumAnalyzer?
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var stopTask: Task<Void, Never>?

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func requestPermission() {
        CGRequestScreenCaptureAccess()
    }

    /// Runs capture while music plays; stops a few seconds after it pauses.
    func update(shouldRun: Bool) {
        if shouldRun {
            stopTask?.cancel()
            stopTask = nil
            start()
        } else if stream != nil && stopTask == nil {
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                self?.stop()
            }
        }
    }

    private func start() {
        guard stream == nil, !isStarting, Self.hasPermission else { return }
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first else { return }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.capturesAudio = true
                configuration.excludesCurrentProcessAudio = true
                configuration.sampleRate = 48_000
                configuration.channelCount = 2
                // Video is mandatory but unused: keep it tiny and slow.
                configuration.width = 2
                configuration.height = 2
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
                configuration.queueDepth = 3

                let analyzer = SpectrumAnalyzer { [weak self] levels in
                    Task { @MainActor in self?.levels = levels }
                }
                let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
                try stream.addStreamOutput(analyzer, type: .audio, sampleHandlerQueue: analyzer.queue)
                try stream.addStreamOutput(analyzer, type: .screen, sampleHandlerQueue: analyzer.queue)
                try await stream.startCapture()
                self.stream = stream
                self.analyzer = analyzer
            } catch {
                self.stream = nil
            }
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        let stream = self.stream
        self.stream = nil
        analyzer = nil
        levels = []
        Task { try? await stream?.stopCapture() }
    }
}

/// FFT over 2048-sample windows → 6 bands between 60 Hz and 12 kHz, with fast attack / slow release.
private final class SpectrumAnalyzer: NSObject, SCStreamOutput, @unchecked Sendable {
    let queue = DispatchQueue(label: "uz.xazratbek.Islet.spectrum", qos: .userInteractive)

    private let onLevels: @Sendable ([Float]) -> Void
    private let size = 2048
    private let fft: vDSP.FFT<DSPSplitComplex>
    private let window: [Float]
    private var samples: [Float] = []
    private var smoothed = [Float](repeating: 0, count: 6)
    private var lastEmit = Date.distantPast
    private let bandEdges: [Float] = [60, 150, 400, 1_000, 2_500, 6_000, 12_000]

    init(onLevels: @escaping @Sendable ([Float]) -> Void) {
        self.onLevels = onLevels
        fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: 2048, isHalfWindow: false)
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let buffer = list.first, let data = buffer.mData else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let pointer = data.bindMemory(to: Float.self, capacity: count)
            samples.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count))
        }
        while samples.count >= size {
            analyze(Array(samples.prefix(size)))
            samples.removeFirst(size / 2)
        }
    }

    private func analyze(_ frame: [Float]) {
        let windowed = vDSP.multiply(frame, window)
        let half = size / 2
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)

        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                windowed.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                        vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                    }
                }
                fft.forward(input: split, output: &split)
                vDSP.absolute(split, result: &magnitudes)
            }
        }

        let binWidth: Float = 48_000 / Float(size)
        var bands = [Float](repeating: 0, count: bandEdges.count - 1)
        for band in 0..<bands.count {
            let low = max(1, Int(bandEdges[band] / binWidth))
            let high = min(half - 1, max(low + 1, Int(bandEdges[band + 1] / binWidth)))
            let slice = magnitudes[low..<high]
            let mean = slice.reduce(0, +) / Float(slice.count)
            // ~-50 dB … 0 dB → 0 … 1, gently lifting the highs which carry less energy.
            let decibels = 20 * log10(max(mean / Float(size), 1e-7)) + Float(band) * 2.5
            bands[band] = min(max((decibels + 62) / 52, 0), 1)
        }

        for index in bands.indices {
            let target = bands[index]
            let factor: Float = target > smoothed[index] ? 0.65 : 0.18
            smoothed[index] += (target - smoothed[index]) * factor
        }

        let now = Date()
        guard now.timeIntervalSince(lastEmit) >= 1.0 / 30 else { return }
        lastEmit = now
        onLevels(smoothed)
    }
}
