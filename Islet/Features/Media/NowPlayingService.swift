import AppKit
import SwiftUI
import Observation

struct NowPlayingInfo: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var elapsed: Double
    var timestamp: Date
    var rate: Double
    var isPlaying: Bool
    var bundleID: String?
    var isExplicit = false

    func elapsed(at date: Date) -> Double {
        var value = elapsed
        if isPlaying { value += date.timeIntervalSince(timestamp) * (rate > 0 ? rate : 1) }
        if duration > 0 { value = min(value, duration) }
        return max(0, value)
    }
}

/// Reads system-wide Now Playing through the MediaRemote adapter (perl + helper dylib).
@MainActor
@Observable
final class NowPlayingService {
    private(set) var info: NowPlayingInfo?
    private(set) var artwork: NSImage?
    private(set) var artworkColor: Color = .white
    private(set) var isAvailable = true
    private(set) var showsCompact = false
    /// Apple Music favorite state for the current track; nil when unknown or unsupported.
    private(set) var isFavorite: Bool?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var isStopped = true
    @ObservationIgnored private var restartAttempts = 0
    @ObservationIgnored private var compactHideTask: Task<Void, Never>?
    @ObservationIgnored var onTrackChange: ((NowPlayingInfo?) -> Void)?

    var hasMedia: Bool { !(info?.title.isEmpty ?? true) }
    var isPlaying: Bool { info?.isPlaying ?? false }

    /// Only Music exposes a scriptable favorite; other players have no public "like" API.
    var supportsFavorite: Bool { info?.bundleID == MusicScripting.bundleID }

    var appIcon: NSImage? {
        info?.bundleID.flatMap { AppInfo.icon(for: $0) }
    }

    // MARK: - Lifecycle

    func start() {
        guard isStopped else { return }
        isStopped = false
        launch()
    }

    func stop() {
        isStopped = true
        compactHideTask?.cancel()
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
        info = nil
        artwork = nil
        showsCompact = false
    }

    private func launch() {
        guard let script = Bundle.main.path(forResource: "mediaremote-adapter", ofType: "pl"),
              let library = Bundle.main.path(forResource: "libMediaRemoteAdapter", ofType: "dylib") else {
            isAvailable = false
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [script, library]
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        process.standardError = FileHandle.nullDevice

        let reader = LineReader { [weak self] message in
            Task { @MainActor in self?.apply(message) }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            reader.consume(data)
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleTermination() }
        }

        do {
            try process.run()
            self.process = process
            self.input = input.fileHandleForWriting
            isAvailable = true
        } catch {
            isAvailable = false
        }
    }

    private func handleTermination() {
        process = nil
        input = nil
        guard !isStopped else { return }
        restartAttempts += 1
        let delay = min(pow(2.0, Double(restartAttempts)), 30)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !self.isStopped, self.process == nil else { return }
            self.launch()
        }
    }

    // MARK: - Commands

    private func send(_ command: String) {
        guard let input, let data = (command + "\n").data(using: .utf8) else { return }
        try? input.write(contentsOf: data)
    }

    func togglePlayPause() {
        if var current = info {
            let now = Date()
            current.elapsed = current.elapsed(at: now)
            current.timestamp = now
            current.isPlaying.toggle()
            info = current
        }
        send("toggle")
    }

    func nextTrack() { send("next") }
    func previousTrack() { send("previous") }

    func seek(to seconds: Double) {
        if var current = info {
            current.elapsed = seconds
            current.timestamp = Date()
            info = current
        }
        send("seek \(seconds)")
    }

    func toggleFavorite() {
        guard supportsFavorite else { return }
        let target = !(isFavorite ?? false)
        isFavorite = target
        UserDefaults.standard.set(true, forKey: MusicScripting.usedKey)
        MusicScripting.setFavorite(target) { [weak self] succeeded in
            guard !succeeded else { return }
            Task { @MainActor in self?.isFavorite = !target }
        }
    }

    private func refreshFavorite() {
        isFavorite = nil
        // Don't trigger the Automation prompt until the user has used the star once.
        guard supportsFavorite, UserDefaults.standard.bool(forKey: MusicScripting.usedKey) else { return }
        let title = info?.title
        MusicScripting.isFavorite { [weak self] value in
            Task { @MainActor in
                guard let self, self.info?.title == title else { return }
                self.isFavorite = value
            }
        }
    }

    func openSourceApp() {
        guard let bundleID = info?.bundleID else { return }
        AppInfo.open(bundleID: bundleID)
    }

    #if DEBUG
    /// Fake track for screenshots without starting real playback.
    func debugShowSample() {
        info = NowPlayingInfo(
            title: "Lose Yourself (From \"8 Mile\")", artist: "Eminem", album: "Curtain Call",
            duration: 326, elapsed: 40, timestamp: Date(), rate: 1, isPlaying: true,
            bundleID: MusicScripting.bundleID, isExplicit: true
        )
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Music.app")
        artwork = icon
        artworkColor = icon.vividAverageColor().map(Color.init(nsColor:)) ?? .white
        updateCompactVisibility()
    }
    #endif

    // MARK: - Updates

    private func apply(_ message: AdapterMessage) {
        restartAttempts = 0
        guard case .info(let newInfo, let artworkUpdate) = message else { return }

        let trackChanged = newInfo?.title != info?.title || newInfo?.artist != info?.artist
        info = newInfo

        switch artworkUpdate {
        case .unchanged:
            break
        case .cleared:
            artwork = nil
            artworkColor = .white
        case .image(let image, let color):
            artwork = image
            artworkColor = color.map(Color.init(nsColor:)) ?? .white
        }

        updateCompactVisibility()
        if trackChanged {
            refreshFavorite()
            onTrackChange?(newInfo)
        }
    }

    private func updateCompactVisibility() {
        compactHideTask?.cancel()
        if hasMedia && isPlaying {
            showsCompact = true
        } else if showsCompact {
            // Paused media lingers so a quick pause doesn't collapse the island. But a player that
            // quit (no media at all) must collapse promptly — otherwise an empty black island is
            // left sitting in the notch for several seconds.
            let delay: Duration = hasMedia ? .seconds(6) : .milliseconds(800)
            compactHideTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !(self.hasMedia && self.isPlaying) else { return }
                self.showsCompact = false
            }
        }
    }
}

// MARK: - Adapter protocol

enum ArtworkUpdate {
    case unchanged
    case cleared
    case image(NSImage, NSColor?)
}

enum AdapterMessage {
    case ready
    case info(NowPlayingInfo?, ArtworkUpdate)
}

/// Splits the adapter's stdout into JSON lines and decodes them off the main thread.
private final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let handler: @Sendable (AdapterMessage) -> Void

    init(handler: @escaping @Sendable (AdapterMessage) -> Void) {
        self.handler = handler
    }

    func consume(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            lines.append(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        lock.unlock()
        for line in lines {
            if let message = Self.decode(line) { handler(message) }
        }
    }

    private static func decode(_ line: Data) -> AdapterMessage? {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = json["type"] as? String else { return nil }
        guard type == "info" else { return type == "ready" ? .ready : nil }

        let title = json["title"] as? String ?? ""
        let info: NowPlayingInfo? = title.isEmpty ? nil : NowPlayingInfo(
            title: title,
            artist: json["artist"] as? String ?? "",
            album: json["album"] as? String ?? "",
            duration: json["duration"] as? Double ?? 0,
            elapsed: json["elapsed"] as? Double ?? 0,
            timestamp: (json["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) } ?? Date(),
            rate: json["rate"] as? Double ?? 0,
            isPlaying: (json["playing"] as? Bool) ?? ((json["playing"] as? Int) == 1),
            bundleID: json["bundle"] as? String,
            isExplicit: (json["explicit"] as? Bool) ?? false
        )

        var artwork = ArtworkUpdate.unchanged
        if let encoded = json["artwork"] as? String {
            if encoded.isEmpty {
                artwork = .cleared
            } else if let data = Data(base64Encoded: encoded), let image = NSImage(data: data) {
                artwork = .image(image, image.vividAverageColor())
            }
        }
        return .info(info, artwork)
    }
}

// MARK: - Music favorites

/// Favorites the current Music track through AppleScript. Runs `osascript` so the Automation
/// prompt never blocks the main thread.
enum MusicScripting {
    static let bundleID = "com.apple.Music"
    static let usedKey = "musicFavoritesUsed"

    static func isFavorite(completion: @escaping @Sendable (Bool?) -> Void) {
        run("""
        tell application "Music"
            try
                return favorited of current track
            on error
                return loved of current track
            end try
        end tell
        """) { output in
            completion(output.map { $0 == "true" })
        }
    }

    static func setFavorite(_ value: Bool, completion: @escaping @Sendable (Bool) -> Void) {
        run("""
        tell application "Music"
            try
                set favorited of current track to \(value)
            on error
                set loved of current track to \(value)
            end try
        end tell
        """) { output in
            completion(output != nil)
        }
    }

    private static func run(_ source: String, completion: @escaping @Sendable (String?) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { process in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            completion(process.terminationStatus == 0 ? text : nil)
        }
        do {
            try process.run()
        } catch {
            completion(nil)
        }
    }
}
