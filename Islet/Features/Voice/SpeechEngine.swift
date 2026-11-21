import Foundation
import Observation
@preconcurrency import FluidAudio

/// NVIDIA Parakeet TDT 0.6B v3 speech-to-text, run on the Neural Engine through FluidAudio's
/// Core ML port. This is the only file that imports FluidAudio, so a library update can only
/// break here. Shared by dictation, call captions and voice reminders.
///
/// The model (~480 MB) downloads from Hugging Face on first use into
/// ~/Library/Application Support/FluidAudio/Models and is compiled for the ANE once.
@MainActor
@Observable
final class SpeechEngine {
    enum Status: Equatable {
        case idle
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    /// Parakeet's only input format: 16 kHz mono Float32.
    nonisolated static let sampleRate: Double = 16_000

    private(set) var status: Status = .idle

    var isReady: Bool { status == .ready }

    @ObservationIgnored private var manager: AsrManager?
    @ObservationIgnored private var decoderLayers = 2
    @ObservationIgnored private var prepareTask: Task<Void, Never>?
    @ObservationIgnored private let settings = AppSettings.shared

    private static let version: AsrModelVersion = .v3

    static var modelDirectory: URL { AsrModels.defaultCacheDirectory(for: version) }

    static var isDownloaded: Bool { AsrModels.modelsExist(at: modelDirectory, version: version) }

    /// Downloads (if needed) and loads the model. Safe to call repeatedly.
    func prepare() {
        guard manager == nil, prepareTask == nil else { return }
        status = Self.isDownloaded ? .loading : .downloading(0)
        prepareTask = Task { [weak self] in
            do {
                let models = try await AsrModels.downloadAndLoad(version: Self.version) { [weak self] progress in
                    let fraction = progress.fractionCompleted
                    let compiling: Bool
                    if case .compiling = progress.phase { compiling = true } else { compiling = false }
                    Task { @MainActor [weak self] in
                        guard let self, self.manager == nil, self.prepareTask != nil else { return }
                        self.status = compiling ? .loading : .downloading(fraction)
                    }
                }
                let manager = AsrManager(config: .default)
                try await manager.loadModels(models)
                let layers = await manager.decoderLayerCount
                guard let self else { return }
                self.manager = manager
                self.decoderLayers = layers
                self.status = .ready
                self.prepareTask = nil
                IsletLog.write("voice", "Parakeet v3 ready")
            } catch {
                guard let self else { return }
                self.status = .failed(error.localizedDescription)
                self.prepareTask = nil
                IsletLog.write("voice", "model prepare failed: \(error)")
            }
        }
    }

    /// Starts preparing if needed and waits (up to `timeout`) until the model is usable.
    func waitUntilReady(timeout: Duration = .seconds(600)) async -> Bool {
        prepare()
        let deadline = ContinuousClock.now + timeout
        while !isReady {
            if case .failed = status { return false }
            if ContinuousClock.now > deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return true
    }

    /// Transcribes 16 kHz mono samples. Audio longer than the model's 15 s window is chunked
    /// internally by FluidAudio. Returns "" for silence or noise.
    func transcribe(_ samples: [Float]) async throws -> String {
        guard let manager else { throw ASRError.notInitialized }
        // The model rejects clips under ~1 s; pad short ones with silence.
        let minimum = Int(Self.sampleRate)
        let input = samples.count < minimum ? samples + [Float](repeating: 0, count: minimum - samples.count) : samples
        var state = TdtDecoderState.make(decoderLayers: decoderLayers)
        let result = try await manager.transcribe(input, decoderState: &state, language: languageHint)
        return Self.clean(result.text)
    }

    /// Frees the model's memory (several hundred MB) when no voice feature is on.
    func unload() {
        prepareTask?.cancel()
        prepareTask = nil
        let manager = self.manager
        self.manager = nil
        status = .idle
        Task { await manager?.cleanup() }
    }

    func deleteModel() {
        unload()
        try? FileManager.default.removeItem(at: Self.modelDirectory)
    }

    /// Bytes the downloaded model takes on disk.
    static func diskSize() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: modelDirectory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    private var languageHint: Language? {
        switch settings.voiceLanguage {
        case .auto: nil
        case .english: .english
        case .russian: .russian
        }
    }

    /// Parakeet emits a lone "." or nothing for silence and noise.
    private static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return "" }
        return trimmed
    }
}
