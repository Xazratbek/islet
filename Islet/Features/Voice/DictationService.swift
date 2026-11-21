import AppKit
import Observation

/// Push-to-talk dictation: records the microphone, shows a live Parakeet preview in the island,
/// then pastes the final text into the frontmost app — or saves it as a reminder.
@MainActor
@Observable
final class DictationService {
    enum Phase: Equatable {
        case idle
        case listening
        case transcribing
        case done(String)
        case failed(String)
    }

    enum Target: Equatable { case paste, reminder }

    private(set) var phase: Phase = .idle
    private(set) var target: Target = .paste
    /// Live transcript of what has been said so far (refreshed about once a second).
    private(set) var preview = ""
    /// Microphone loudness, 0…1, for the level bars.
    private(set) var level: Float = 0
    /// Started with a quick tap: keeps listening until the key is tapped again.
    private(set) var isHandsFree = false

    var isActive: Bool { phase != .idle }
    var isListening: Bool { phase == .listening }

    /// Saves a spoken reminder; returns false when Reminders access is missing.
    @ObservationIgnored var onReminder: ((String) -> Bool)?

    @ObservationIgnored private let engine: SpeechEngine
    @ObservationIgnored private let settings = AppSettings.shared
    @ObservationIgnored private let mic = MicrophoneCapture()
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var session = 0

    /// Whisper-style apps cap a single take; this keeps memory and latency bounded.
    private static let maxDuration: Double = 300
    /// Parakeet's window is 15 s; the live preview transcribes the most recent part.
    private static let previewWindow: Double = 14

    init(engine: SpeechEngine) {
        self.engine = engine
    }

    /// Text for the island's line under the notch.
    var displayText: String {
        switch phase {
        case .idle: return ""
        case .listening:
            if !preview.isEmpty { return preview }
            return isHandsFree ? "Listening… tap again to finish" : "Listening…"
        case .transcribing:
            if !engine.isReady { return modelStatusText }
            return preview.isEmpty ? "Transcribing…" : preview
        case .done(let text): return text
        case .failed(let message): return message
        }
    }

    private var modelStatusText: String {
        switch engine.status {
        case .downloading(let fraction): "Downloading Parakeet model… \(Int(fraction * 100))%"
        case .loading: "Preparing Parakeet model…"
        default: "Waiting for the model…"
        }
    }

    // MARK: - Control

    func start(target: Target) {
        // A new take while the last one is still transcribing would drop its text.
        if phase == .listening || phase == .transcribing { return }
        hideTask?.cancel()
        session += 1
        let session = self.session
        self.target = target
        preview = ""
        level = 0
        isHandsFree = false
        engine.prepare()

        switch MicrophoneCapture.permission {
        case .authorized:
            begin(session)
        case .notDetermined:
            phase = .listening
            Task {
                let granted = await MicrophoneCapture.requestPermission()
                guard session == self.session else { return }
                granted ? self.begin(session) : self.fail("Microphone access is off — see Settings › Voice")
            }
        default:
            fail("Microphone access is off — see Settings › Voice")
        }
    }

    func setTarget(_ target: Target) {
        guard isListening else { return }
        self.target = target
    }

    func latch() {
        guard isListening else { return }
        isHandsFree = true
    }

    /// Stops recording and delivers the transcript.
    func finish() {
        guard phase == .listening else { return }
        let session = self.session
        loopTask?.cancel()
        loopTask = nil
        mic.stop()
        level = 0
        isHandsFree = false
        let buffer = mic.buffer
        let seconds = Double(buffer.count) / SpeechEngine.sampleRate
        let stats = String(format: "%.1fs audio (held %.1fs), peak %.4f, voice %@", seconds,
                           Date().timeIntervalSince(startDate), buffer.peak, buffer.hasVoice(since: 0) ? "yes" : "no")
        guard seconds >= 0.35 else {
            // An accidental tap (or released while the permission prompt was up — the new
            // session stops that grant from starting the mic).
            IsletLog.write("voice", "take dropped: \(stats)")
            self.session += 1
            hide(after: 0)
            return
        }
        // Transcribed even when it seemed quiet: Parakeet returns nothing for real silence, and
        // a soft voice under the level threshold still gets typed.
        phase = .transcribing
        let samples = buffer.snapshot()
        Task {
            guard await engine.waitUntilReady(), session == self.session else {
                if session == self.session { fail("Parakeet model isn't available") }
                return
            }
            do {
                let started = Date()
                let text = try await engine.transcribe(samples)
                IsletLog.write("voice", "take: \(stats) → \(text.count) chars in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                guard session == self.session else { return }
                await deliver(text)
            } catch {
                guard session == self.session else { return }
                IsletLog.write("voice", "dictation transcribe failed: \(error)")
                fail("Couldn't transcribe")
            }
        }
    }

    func cancel() {
        guard isActive else { return }
        if isListening {
            let buffer = mic.buffer
            IsletLog.write("voice", String(format: "take cancelled: %.1fs audio, peak %.4f",
                                           Double(buffer.count) / SpeechEngine.sampleRate, buffer.peak))
        }
        session += 1
        loopTask?.cancel()
        loopTask = nil
        mic.stop()
        isHandsFree = false
        hide(after: 0)
    }

    /// Mic button in the To-Do tab.
    func toggleReminder() {
        if isListening { finish() } else { start(target: .reminder) }
    }

    // MARK: - Internals

    private func begin(_ session: Int) {
        do {
            try mic.start(preferBuiltIn: settings.voiceMicrophone == .builtIn)
            startDate = Date()
        } catch {
            IsletLog.write("voice", "mic start failed: \(error)")
            fail("Microphone unavailable")
            return
        }
        phase = .listening
        lastPreview = .distantPast
        previewInFlight = false
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, session == self.session, self.phase == .listening else { return }
                self.tick(session)
            }
        }
    }

    @ObservationIgnored private var startDate = Date()
    @ObservationIgnored private var lastPreview = Date.distantPast
    @ObservationIgnored private var previewInFlight = false

    private func tick(_ session: Int) {
        let buffer = mic.buffer
        level = buffer.level
        if Double(buffer.count) / SpeechEngine.sampleRate >= Self.maxDuration {
            finish()
            return
        }
        guard engine.isReady, !previewInFlight, Date().timeIntervalSince(lastPreview) > 0.45,
              buffer.hasVoice(since: 0) else { return }
        lastPreview = Date()
        previewInFlight = true
        let tail = buffer.tail(seconds: Self.previewWindow)
        Task { [weak self] in
            guard let self else { return }
            let text = (try? await self.engine.transcribe(tail)) ?? ""
            self.previewInFlight = false
            guard session == self.session, self.phase == .listening, !text.isEmpty else { return }
            self.preview = text
        }
    }

    private func deliver(_ text: String) async {
        guard !text.isEmpty else {
            fail("No speech recognized")
            return
        }
        preview = text
        switch target {
        case .paste:
            phase = .done(text)
            IsletLog.write("voice", "dictated \(text.count) chars")
            await TextInserter.insert(text, restoreClipboard: settings.dictationRestoreClipboard)
            hide(after: 1.2)
        case .reminder:
            if onReminder?(text) == true {
                phase = .done("Reminder added: \(text)")
                hide(after: 2.2)
            } else {
                fail("Allow Reminders access in Settings")
            }
        }
    }

    private func fail(_ message: String) {
        mic.stop()
        loopTask?.cancel()
        loopTask = nil
        level = 0
        phase = .failed(message)
        hide(after: 2.5)
    }

    private func hide(after seconds: Double) {
        hideTask?.cancel()
        guard seconds > 0 else {
            phase = .idle
            preview = ""
            return
        }
        let session = self.session
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, session == self.session else { return }
            self.phase = .idle
            self.preview = ""
        }
    }
}
