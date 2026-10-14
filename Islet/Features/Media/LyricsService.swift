import AppKit
import Foundation
import Observation

struct LyricLine: Equatable {
    let time: Double
    let text: String
}

/// Time-synced lyrics from LRCLIB (free, no API key).
@MainActor
@Observable
final class LyricsService {
    private(set) var lines: [LyricLine] = []
    /// The line being sung right now, tracked on a timer so the compact island can resize to it.
    private(set) var compactLine: String?

    @ObservationIgnored var elapsedProvider: (() -> Double?)?
    @ObservationIgnored private var currentKey: String?
    @ObservationIgnored private var cache: [String: [LyricLine]] = [:]
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var lineTimer: Timer?

    /// Rendered width of `compactLine` in the compact strip's font, used to widen the island to fit.
    var compactLineWidth: CGFloat {
        guard let compactLine, !compactLine.isEmpty else { return 0 }
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        return ceil((compactLine as NSString).size(withAttributes: [.font: font]).width)
    }

    func startLineTracking() {
        guard lineTimer == nil else { return }
        lineTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCompactLine() }
        }
    }

    func stopLineTracking() {
        lineTimer?.invalidate()
        lineTimer = nil
        if compactLine != nil { compactLine = nil }
    }

    private func updateCompactLine() {
        guard AppSettings.shared.showLyrics, !lines.isEmpty, let elapsed = elapsedProvider?() else {
            if compactLine != nil { compactLine = nil }
            return
        }
        let text = line(at: elapsed)
        if compactLine != text { compactLine = text }
    }

    func update(for info: NowPlayingInfo?) {
        guard AppSettings.shared.showLyrics, let info, !info.title.isEmpty else {
            fetchTask?.cancel()
            currentKey = nil
            lines = []
            compactLine = nil
            return
        }
        let key = "\(info.artist)|\(info.title)"
        guard key != currentKey else { return }
        currentKey = key
        fetchTask?.cancel()

        if let cached = cache[key] {
            lines = cached
            return
        }
        lines = []
        fetchTask = Task { [weak self] in
            let result = await Self.fetch(title: info.title, artist: info.artist, album: info.album, duration: info.duration)
            guard let self, !Task.isCancelled, self.currentKey == key else { return }
            self.cache[key] = result
            self.lines = result
        }
    }

    func line(at elapsed: Double) -> String? {
        guard let index = currentIndex(at: elapsed) else { return nil }
        let text = lines[index].text
        return text.isEmpty ? "♪" : text
    }

    /// Index of the line being sung at `elapsed` (the last line whose timestamp has passed).
    func currentIndex(at elapsed: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0, high = lines.count - 1, match = -1
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= elapsed + 0.25 {
                match = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return match >= 0 ? match : nil
    }

    // MARK: - Network

    /// Tries several independent providers in order and returns the first synced result, so one
    /// source being offline or lacking a track doesn't leave the island without lyrics.
    private nonisolated static func fetch(title: String, artist: String, album: String, duration: Double) async -> [LyricLine] {
        if let lines = await fetchLRCLIB(title: title, artist: artist, album: album, duration: duration), !lines.isEmpty {
            IsletLog.write("hud", "lyrics: LRCLIB → \(lines.count) lines")
            return lines
        }
        if let lines = await fetchNetEase(title: title, artist: artist, duration: duration), !lines.isEmpty {
            IsletLog.write("hud", "lyrics: NetEase → \(lines.count) lines")
            return lines
        }
        IsletLog.write("hud", "lyrics: none found for \(artist) — \(title)")
        return []
    }

    private nonisolated static func fetchLRCLIB(title: String, artist: String, album: String, duration: Double) async -> [LyricLine]? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var query = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        if !album.isEmpty { query.append(URLQueryItem(name: "album_name", value: album)) }
        if duration > 0 { query.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded())))) }
        components.queryItems = query
        if let synced = await request(components.url)?["syncedLyrics"] as? String { return parse(synced) }

        var search = URLComponents(string: "https://lrclib.net/api/search")!
        search.queryItems = [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: artist)]
        guard let url = search.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Islet/1.0 (personal macOS notch app)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let results = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        // Pick the synced result whose duration is closest to the track's — avoids matching a
        // different edit/cover with lyrics that don't line up (the main cause of wrong lyrics).
        let synced = results.filter { $0["syncedLyrics"] is String }
        let best = duration > 0
            ? synced.min { abs(($0["duration"] as? Double ?? 1e9) - duration) < abs(($1["duration"] as? Double ?? 1e9) - duration) }
            : synced.first
        guard let lyrics = best?["syncedLyrics"] as? String else { return nil }
        return parse(lyrics)
    }

    /// NetEase Cloud Music — strong coverage for Russian/CIS and international pop that LRCLIB misses.
    private nonisolated static func fetchNetEase(title: String, artist: String, duration: Double) async -> [LyricLine]? {
        func netEaseRequest(_ url: URL?) async -> [String: Any]? {
            guard let url else { return nil }
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
            request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        var search = URLComponents(string: "https://music.163.com/api/search/get")!
        search.queryItems = [
            URLQueryItem(name: "s", value: "\(artist) \(title)"),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let result = await netEaseRequest(search.url)?["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]], !songs.isEmpty else { return nil }
        // NetEase is a Chinese catalogue: for a song it doesn't have (e.g. an Uzbek track) its search
        // still returns unrelated Chinese songs. Only accept a result whose title shares a word with
        // the request (and, when known, has a close duration) — otherwise return nothing so we show
        // no lyrics instead of a wrong song's words.
        let wantTitle = normalizedTokens(title)
        let candidates = songs.filter { song in
            guard let name = song["name"] as? String else { return false }
            let overlap = !wantTitle.isEmpty && !wantTitle.isDisjoint(with: normalizedTokens(name))
            let durOK = duration <= 0 || abs((song["duration"] as? Double ?? 0) / 1000 - duration) <= 6
            return overlap && durOK
        }
        let chosen = duration > 0
            ? candidates.min { abs(($0["duration"] as? Double ?? 1e12) / 1000 - duration) < abs(($1["duration"] as? Double ?? 1e12) / 1000 - duration) }
            : candidates.first
        guard let id = chosen?["id"] as? Int else { return nil }

        var lyric = URLComponents(string: "https://music.163.com/api/song/lyric")!
        lyric.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "lv", value: "1"), URLQueryItem(name: "kv", value: "1"), URLQueryItem(name: "tv", value: "-1"),
        ]
        guard let lrc = await netEaseRequest(lyric.url)?["lrc"] as? [String: Any],
              let text = lrc["lyric"] as? String else { return nil }
        return parse(text)
    }

    private nonisolated static func request(_ url: URL?) async -> [String: Any]? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Islet/1.0 (personal macOS notch app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Lowercased alphanumeric word tokens (length ≥ 2) for loose title matching. CJK runs have no
    /// spaces, so they collapse into one token that never overlaps Latin/Cyrillic titles.
    private nonisolated static func normalizedTokens(_ s: String) -> Set<String> {
        let cleaned = s.lowercased().map { ($0.isLetter || $0.isNumber) ? $0 : " " }
        return Set(String(cleaned).split(separator: " ").map(String.init).filter { $0.count >= 2 })
    }

    private nonisolated static func parse(_ lrc: String) -> [LyricLine] {
        let pattern = /\[(\d+):(\d+(?:\.\d+)?)\]/
        var result: [LyricLine] = []
        for rawLine in lrc.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine)
            let stamps = line.matches(of: pattern)
            guard let last = stamps.last else { continue }
            let text = line[last.range.upperBound...].trimmingCharacters(in: .whitespaces)
            for stamp in stamps {
                let minutes = Double(stamp.output.1) ?? 0
                let seconds = Double(stamp.output.2) ?? 0
                result.append(LyricLine(time: minutes * 60 + seconds, text: text))
            }
        }
        return result.sorted { $0.time < $1.time }
    }
}
