import AppKit
import Observation

/// Live progress for browser downloads in ~/Downloads. Safari, Chrome and Firefox publish
/// `NSProgress` for the file they write; as a fallback, partial files (.download, .crdownload,
/// .part) are watched directly and shown as indeterminate.
@MainActor
@Observable
final class DownloadMonitor {
    struct Download: Identifiable, Equatable {
        let id: UUID
        var name: String
        var path: String
        /// nil while the total size is unknown.
        var fraction: Double?
    }

    private(set) var downloads: [Download] = []

    @ObservationIgnored var onFinished: ((DownloadItem) -> Void)?
    @ObservationIgnored private var subscriber: Any?
    @ObservationIgnored private var progresses: [UUID: Progress] = [:]
    @ObservationIgnored private var fallback: [String: UUID] = [:]
    @ObservationIgnored private var pollTimer: Timer?
    @ObservationIgnored private var folderSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    private static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial"]

    var isActive: Bool { !downloads.isEmpty }

    var overallFraction: Double? {
        let known = downloads.compactMap(\.fraction)
        guard !known.isEmpty, known.count == downloads.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    var title: String {
        downloads.count == 1 ? downloads[0].name : "\(downloads.count) downloads"
    }

    func start() {
        guard subscriber == nil else { return }
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            nonisolated(unsafe) let progress = progress
            let id = UUID()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.track(progress, id: id) }
            }
            return {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.finish(id) }
                }
            }
        }
        watchFolder()
        scanFolder()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
    }

    func stop() {
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        pollTimer?.invalidate()
        pollTimer = nil
        folderSource?.cancel()
        folderSource = nil
        progresses.removeAll()
        fallback.removeAll()
        downloads.removeAll()
    }

    func revealFolder() {
        NSWorkspace.shared.open(folder)
    }

    // MARK: - Progress subscription

    private func track(_ progress: Progress, id: UUID) {
        guard let url = progress.fileURL ?? (progress.userInfo[.fileURLKey] as? URL) else { return }
        let path = url.standardizedFileURL.path
        if let existing = fallback.removeValue(forKey: path) {
            downloads.removeAll { $0.id == existing }
        }
        progresses[id] = progress
        downloads.append(Download(id: id, name: Self.displayName(for: url), path: path, fraction: Self.fraction(of: progress)))
    }

    private func finish(_ id: UUID) {
        guard let progress = progresses.removeValue(forKey: id),
              let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        let download = downloads.remove(at: index)
        guard !progress.isCancelled else { return }
        reportFinished(path: download.path)
    }

    private func poll() {
        for (id, progress) in progresses {
            guard let index = downloads.firstIndex(where: { $0.id == id }) else { continue }
            let fraction = Self.fraction(of: progress)
            if downloads[index].fraction != fraction { downloads[index].fraction = fraction }
        }
    }

    // MARK: - Partial-file fallback

    private func watchFolder() {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scanFolder() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        folderSource = source
    }

    private func scanFolder() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let partials = Set(names.filter { Self.partialExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { folder.appendingPathComponent($0).standardizedFileURL.path })
        let progressPaths = Set(downloads.filter { progresses[$0.id] != nil }.map(\.path))

        for path in partials where fallback[path] == nil && !progressPaths.contains(path) {
            let id = UUID()
            fallback[path] = id
            downloads.append(Download(id: id, name: Self.displayName(for: URL(fileURLWithPath: path)), path: path, fraction: nil))
        }
        for (path, id) in fallback where !partials.contains(path) {
            fallback.removeValue(forKey: path)
            downloads.removeAll { $0.id == id }
            reportFinished(path: path)
        }
    }

    private func reportFinished(path: String) {
        let url = URL(fileURLWithPath: path)
        let final = Self.partialExtensions.contains(url.pathExtension.lowercased()) ? url.deletingPathExtension() : url
        // The browser renames the partial file a moment after progress ends.
        Task { @MainActor [weak self] in
            for _ in 0..<6 {
                if FileManager.default.fileExists(atPath: final.path) {
                    self?.onFinished?(DownloadItem(url: final))
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func fraction(of progress: Progress) -> Double? {
        progress.totalUnitCount > 0 && !progress.isIndeterminate ? min(max(progress.fractionCompleted, 0), 1) : nil
    }

    private static func displayName(for url: URL) -> String {
        partialExtensions.contains(url.pathExtension.lowercased())
            ? url.deletingPathExtension().lastPathComponent
            : url.lastPathComponent
    }
}
