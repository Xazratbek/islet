import AppKit
import Observation

/// Live captions during a detected call. The call app's audio (the other side) — and, when
/// enabled, the microphone (you) — are cut into utterances at pauses, and each utterance is
/// re-transcribed by Parakeet as it grows, so the island shows text while people talk.
@MainActor
@Observable
final class CallCaptionService {
    enum Speaker: String { case them, me }

    struct Line: Identifiable, Equatable {
        let id = UUID()
        let speaker: Speaker
        var text: String
        let date: Date
    }

    /// What the island shows now: the utterance in progress, or the last one for a few seconds.
    private(set) var caption: Line?
    private(set) var lines: [Line] = []
    private(set) var isRunning = false
    private(set) var includesMe = false

    @ObservationIgnored private let engine: SpeechEngine
    @ObservationIgnored private let settings = AppSettings.shared
    @ObservationIgnored private var callID: String?
    @ObservationIgnored private var caller = ""
    @ObservationIgnored private var startDate = Date()
    @ObservationIgnored private var appAudio: AppAudioCapture?
    @ObservationIgnored private var mic: MicrophoneCapture?
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var captionDate = Date.distantPast

    /// A pause this long ends an utterance.
    private static let pause: Double = 0.75
    /// Utterances are cut here even without a pause, to stay inside Parakeet's 15 s window.
    private static let maxUtterance: Double = 12
    /// A caption stays this long after its speaker goes quiet.
    private static let linger: Double = 4

    init(engine: SpeechEngine) {
        self.engine = engine
    }

    /// Follows the current call: starts for a new one, stops when it ends.
    func update(call: OngoingCall?, includeMe: Bool) {
        guard call?.id != callID || (call != nil && includeMe != includesMe) else { return }
        stop()
        guard let call else { return }
        start(call, includeMe: includeMe)
    }

    func stop() {
        guard isRunning else { return }
        loopTask?.cancel()
        loopTask = nil
        appAudio?.stop()
        mic?.stop()
        appAudio = nil
        mic = nil
        if settings.saveCallTranscripts { saveTranscript() }
        IsletLog.write("voice", "captions stopped: \(lines.count) lines")
        callID = nil
        isRunning = false
        caption = nil
        lines = []
    }

    static var transcriptsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Islet/Transcripts", isDirectory: true)
    }

    // MARK: - Internals

    private func start(_ call: OngoingCall, includeMe: Bool) {
        callID = call.id
        caller = call.caller
        startDate = Date()
        includesMe = includeMe
        isRunning = true
        lines = []
        caption = nil
        engine.prepare()

        let appAudio = AppAudioCapture()
        self.appAudio = appAudio
        var lanes = [Lane(speaker: .them, buffer: appAudio.buffer)]
        if includeMe, MicrophoneCapture.permission == .authorized {
            let mic = MicrophoneCapture()
            do {
                try mic.start()
                self.mic = mic
                lanes.append(Lane(speaker: .me, buffer: mic.buffer))
            } catch {
                IsletLog.write("voice", "captions mic failed: \(error)")
            }
        }
        let callID = call.id
        let bundleID = call.bundleID
        let activeLanes = lanes
        loopTask = Task { [weak self] in
            do {
                try await appAudio.start(bundleID: bundleID)
            } catch {
                IsletLog.write("voice", "captions app audio failed: \(error)")
            }
            guard let self, await self.engine.waitUntilReady() else { return }
            IsletLog.write("voice", "captions running for \(bundleID)")
            while !Task.isCancelled, self.callID == callID {
                for lane in activeLanes {
                    await self.process(lane)
                }
                self.expireCaption()
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
    }

    private final class Lane {
        let speaker: Speaker
        let buffer: SampleBuffer

        init(speaker: Speaker, buffer: SampleBuffer) {
            self.speaker = speaker
            self.buffer = buffer
        }
    }

    private func process(_ lane: Lane) async {
        let buffer = lane.buffer
        let total = buffer.count
        guard buffer.hasVoice(since: 0) else {
            // Only silence so far: keep a short pre-roll so the first syllable isn't lost.
            let preroll = Int(0.3 * SpeechEngine.sampleRate)
            if total > preroll * 3 { buffer.discard(upTo: total - preroll) }
            return
        }
        let seconds = Double(total) / SpeechEngine.sampleRate
        let ended = buffer.silenceDuration >= Self.pause || seconds >= Self.maxUtterance
        let samples = buffer.snapshot()
        guard let text = try? await engine.transcribe(samples), isRunning else { return }
        if ended {
            buffer.discard(upTo: total)
            guard !text.isEmpty else { return }
            let line = Line(speaker: lane.speaker, text: text, date: Date())
            lines.append(line)
            show(line)
        } else if !text.isEmpty {
            show(Line(speaker: lane.speaker, text: text, date: Date()))
        }
    }

    private func show(_ line: Line) {
        caption = line
        captionDate = Date()
    }

    private func expireCaption() {
        if caption != nil, Date().timeIntervalSince(captionDate) > Self.linger { caption = nil }
    }

    private func saveTranscript() {
        guard !lines.isEmpty else { return }
        let folder = Self.transcriptsFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        let name = caller.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let url = folder.appendingPathComponent("\(stamp.string(from: startDate)) \(name.isEmpty ? "Call" : name).txt")
        let them = caller.isEmpty ? "Them" : caller
        let body = lines.map { line in
            "[\(time.string(from: line.date))] \(line.speaker == .me ? "Me" : them): \(line.text)"
        }.joined(separator: "\n")
        try? (body + "\n").write(to: url, atomically: true, encoding: .utf8)
        IsletLog.write("voice", "transcript saved: \(url.lastPathComponent)")
    }
}
