import AVFoundation
import CoreAudio
import CoreMedia
import ScreenCaptureKit

/// Thread-safe 16 kHz mono sample store fed from an audio thread and read from the main actor.
final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var levelValue: Float = 0
    private var lastVoiceSample = 0
    private var peakRMS: Float = 0

    /// Roughly -46 dBFS: above the noise floor of a quiet room, below soft speech.
    static let voiceThreshold: Float = 0.006

    func append(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        var sum: Float = 0
        for sample in chunk { sum += sample * sample }
        let rms = (sum / Float(chunk.count)).squareRoot()
        lock.lock()
        samples.append(contentsOf: chunk)
        // Fast attack, slow release, mapped to 0…1 for the level bars.
        let target = min(1, rms * 9)
        levelValue = target > levelValue ? target : levelValue * 0.85 + target * 0.15
        if rms > Self.voiceThreshold { lastVoiceSample = samples.count }
        peakRMS = max(peakRMS, rms)
        lock.unlock()
    }

    var count: Int { lock.withLock { samples.count } }

    var level: Float { lock.withLock { levelValue } }

    /// Loudest chunk so far (RMS), for diagnostics.
    var peak: Float { lock.withLock { peakRMS } }

    /// Seconds since the last chunk loud enough to be speech.
    var silenceDuration: Double {
        lock.withLock { Double(samples.count - lastVoiceSample) / SpeechEngine.sampleRate }
    }

    /// True if anything since `index` was loud enough to be speech.
    func hasVoice(since index: Int) -> Bool {
        lock.withLock { lastVoiceSample > index }
    }

    func snapshot(from start: Int = 0) -> [Float] {
        lock.withLock { Array(samples[min(start, samples.count)...]) }
    }

    /// The last `seconds` of audio.
    func tail(seconds: Double) -> [Float] {
        lock.withLock {
            let count = Int(seconds * SpeechEngine.sampleRate)
            return Array(samples.suffix(count))
        }
    }

    /// Drops everything before `index`, keeping indices relative to the new start.
    func discard(upTo index: Int) {
        lock.withLock {
            let cut = min(index, samples.count)
            samples.removeFirst(cut)
            lastVoiceSample = max(0, lastVoiceSample - cut)
        }
    }

    func reset() {
        lock.withLock {
            samples.removeAll(keepingCapacity: true)
            levelValue = 0
            lastVoiceSample = 0
            peakRMS = 0
        }
    }
}

/// Microphone → 16 kHz mono samples, via AVCaptureSession so a specific device (the MacBook's
/// own microphone) can be chosen without touching the system default. Core Audio converts to
/// 16 kHz mono Float32 before the samples reach us. The orange dot shows only while running.
final class MicrophoneCapture: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let buffer = SampleBuffer()
    private var session: AVCaptureSession?
    private let sampleQueue = DispatchQueue(label: "uz.xazratbek.Islet.mic", qos: .userInteractive)
    /// startRunning/stopRunning block for ~100 ms; keep them off the main thread.
    private let controlQueue = DispatchQueue(label: "uz.xazratbek.Islet.mic-control", qos: .userInteractive)
    private var loggedFormat = false

    static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    var isRunning: Bool { session != nil }

    /// - Parameter preferBuiltIn: record from the MacBook's own microphone instead of the system
    ///   default (a Bluetooth headset's mic opens slowly and in low-quality call mode).
    func start(preferBuiltIn: Bool = false) throws {
        guard session == nil else { return }
        buffer.reset()
        loggedFormat = false
        guard let device = (preferBuiltIn ? Self.builtInMicrophone() : nil) ?? AVCaptureDevice.default(for: .audio) else {
            throw NSError(domain: "Islet.Voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone"])
        }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: SpeechEngine.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw NSError(domain: "Islet.Voice", code: 1, userInfo: [NSLocalizedDescriptionKey: "Microphone busy"])
        }
        session.addInput(input)
        session.addOutput(output)
        self.session = session
        IsletLog.write("voice", "mic: \(device.localizedName)")
        controlQueue.async { session.startRunning() }
    }

    func stop() {
        guard let session else { return }
        self.session = nil
        controlQueue.async { session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return }
        var chunk: [Float] = []
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let first = list.first, let data = first.mData else { return }
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            chunk = Array(UnsafeBufferPointer(start: data.bindMemory(to: Float.self, capacity: count), count: count))
        }
        if !loggedFormat {
            loggedFormat = true
            IsletLog.write("voice", "mic format: \(Int(format.mSampleRate)) Hz, \(format.mChannelsPerFrame) ch")
        }
        // The settings above are normally honoured; fall back to downmix + resample if not.
        let channels = Int(max(1, format.mChannelsPerFrame))
        if channels > 1 {
            chunk = stride(from: 0, to: chunk.count - channels + 1, by: channels).map { start in
                chunk[start..<start + channels].reduce(0, +) / Float(channels)
            }
        }
        if format.mSampleRate > 0, abs(format.mSampleRate - SpeechEngine.sampleRate) > 1 {
            chunk = Self.resample(chunk, from: format.mSampleRate)
        }
        buffer.append(chunk)
    }

    /// Linear-interpolation resample to 16 kHz (fallback only).
    private static func resample(_ samples: [Float], from rate: Double) -> [Float] {
        let ratio = rate / SpeechEngine.sampleRate
        let count = Int(Double(samples.count) / ratio)
        guard count > 0, samples.count > 1 else { return [] }
        return (0..<count).map { index in
            let position = Double(index) * ratio
            let lower = min(Int(position), samples.count - 2)
            let fraction = Float(position - Double(lower))
            return samples[lower] * (1 - fraction) + samples[lower + 1] * fraction
        }
    }

    /// The MacBook's internal microphone.
    static func builtInMicrophone() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices
            .first { UInt32(bitPattern: $0.transportType) == kAudioDeviceTransportTypeBuiltIn }
    }
}

/// System audio of one app (the call app) via ScreenCaptureKit → 16 kHz mono samples.
/// Uses the Screen & System Audio Recording permission Islet already has for call detection.
final class AppAudioCapture: NSObject, SCStreamOutput, @unchecked Sendable {
    let buffer = SampleBuffer()
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "uz.xazratbek.Islet.app-audio", qos: .userInitiated)

    func start(bundleID: String) async throws {
        guard stream == nil else { return }
        buffer.reset()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw NSError(domain: "Islet.Voice", code: 2, userInfo: [NSLocalizedDescriptionKey: "No display to capture"])
        }
        // Audio follows the filter's app scope: only the call app is heard. If ScreenCaptureKit
        // doesn't list it (helper-process apps), fall back to all system audio except Islet's own.
        let apps = content.applications.filter { $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame }
        let filter = apps.isEmpty
            ? SCContentFilter(display: display, excludingWindows: [])
            : SCContentFilter(display: display, including: apps, exceptingWindows: [])
        IsletLog.write("voice", "app audio capture for \(bundleID): \(apps.isEmpty ? "all system audio" : "app only")")

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = Int(SpeechEngine.sampleRate)
        configuration.channelCount = 1
        // Video is mandatory but unused: keep it tiny and slow.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        configuration.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() {
        let stream = self.stream
        self.stream = nil
        Task { try? await stream?.stopCapture() }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        var chunk: [Float] = []
        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let first = list.first, let data = first.mData else { return }
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            chunk = Array(UnsafeBufferPointer(start: data.bindMemory(to: Float.self, capacity: count), count: count))
        }
        buffer.append(chunk)
    }
}
