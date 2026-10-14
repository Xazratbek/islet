import AppKit
import Observation
import QuickLookUI
import UniformTypeIdentifiers

struct ShelfItem: Identifiable, Codable, Equatable {
    let id: UUID
    let path: String
    let isOwnedCopy: Bool
    let addedAt: Date

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Temporary drag-and-drop tray. Dropped files are referenced in place; dropped images,
/// links and text are written into the app's shelf folder.
@MainActor
@Observable
final class ShelfService {
    static let acceptedTypes: [UTType] = [.fileURL, .url, .image, .plainText]

    private(set) var items: [ShelfItem] = []
    private(set) var isZipping = false

    @ObservationIgnored private let quickLook = QuickLookPresenter()

    private let storage: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Islet/Shelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private var indexURL: URL { storage.appendingPathComponent(".shelf.json") }

    func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) else { return }
        items = decoded
            .map { item in
                // Owned copies moved with the app's support folder when the app was renamed.
                let path = item.path
                    .replacingOccurrences(of: "/Application Support/DynamicIsland/", with: "/Application Support/Islet/")
                    .replacingOccurrences(of: "/Application Support/Orol/", with: "/Application Support/Islet/")
                return ShelfItem(id: item.id, path: path, isOwnedCopy: item.isOwnedCopy, addedAt: item.addedAt)
            }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Adding

    func add(urls: [URL]) {
        for url in urls where !items.contains(where: { $0.path == url.path }) {
            items.append(ShelfItem(id: UUID(), path: url.path, isOwnedCopy: false, addedAt: Date()))
        }
        save()
    }

    func add(providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    Task { @MainActor in self?.add(urls: [url]) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                    guard let url else { return }
                    Task { @MainActor in self?.saveWebloc(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                let suggested = provider.suggestedName
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
                    guard let data else { return }
                    Task { @MainActor in self?.saveData(data, name: suggested, fallbackExtension: Self.imageExtension(for: data)) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                _ = provider.loadObject(ofClass: String.self) { [weak self] text, _ in
                    guard let text else { return }
                    Task { @MainActor in self?.saveData(Data(text.utf8), name: "Text", fallbackExtension: "txt") }
                }
            }
        }
    }

    private func saveData(_ data: Data, name: String?, fallbackExtension: String) {
        var fileName = name?.isEmpty == false ? name! : "Dropped \(Self.timestamp())"
        if (fileName as NSString).pathExtension.isEmpty { fileName += ".\(fallbackExtension)" }
        let url = uniqueURL(fileName)
        guard (try? data.write(to: url)) != nil else { return }
        items.append(ShelfItem(id: UUID(), path: url.path, isOwnedCopy: true, addedAt: Date()))
        save()
    }

    private func saveWebloc(_ link: URL) {
        let plist: [String: Any] = ["URL": link.absoluteString]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        saveData(data, name: link.host ?? "Link", fallbackExtension: "webloc")
    }

    private func uniqueURL(_ fileName: String) -> URL {
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var candidate = storage.appendingPathComponent(fileName)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = storage.appendingPathComponent("\(base) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }

    // MARK: - Removing

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        if item.isOwnedCopy { try? FileManager.default.removeItem(at: item.url) }
        save()
    }

    func clear() {
        items.filter(\.isOwnedCopy).forEach { try? FileManager.default.removeItem(at: $0.url) }
        items.removeAll()
        save()
    }

    func didDragOut(_ item: ShelfItem) {
        guard AppSettings.shared.shelfRemoveAfterDrag else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            self.items.removeAll { $0.id == item.id }
            self.save()
        }
    }

    // MARK: - Actions

    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    func open(_ item: ShelfItem) {
        NSWorkspace.shared.open(item.url)
    }

    func reveal(_ items: [ShelfItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    func copyToPasteboard(_ items: [ShelfItem]) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(items.map { $0.url as NSURL })
    }

    func quickLook(_ item: ShelfItem) {
        quickLook.show(url: item.url)
    }

    func zipAll() {
        guard !items.isEmpty, !isZipping else { return }
        isZipping = true
        let sources = items.map(\.url)
        let destination = uniqueURL("Archive \(Self.timestamp()).zip")
        Task.detached(priority: .userInitiated) {
            let success = Self.zip(sources, to: destination)
            await MainActor.run {
                self.isZipping = false
                guard success else { return }
                self.items.append(ShelfItem(id: UUID(), path: destination.path, isOwnedCopy: true, addedAt: Date()))
                self.save()
            }
        }
    }

    private nonisolated static func zip(_ sources: [URL], to destination: URL) -> Bool {
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = staging.appendingPathComponent(destination.deletingPathExtension().lastPathComponent, isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for source in sources {
                try fileManager.copyItem(at: source, to: folder.appendingPathComponent(source.lastPathComponent))
            }
        } catch {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, destination.path]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    // MARK: - Persistence

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: Date())
    }

    private nonisolated static func imageExtension(for data: Data) -> String {
        let bytes = [UInt8](data.prefix(4))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes.starts(with: [0xFF, 0xD8]) { return "jpg" }
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }
        return "tiff"
    }
}

/// Shows the system Quick Look panel for a single file.
@MainActor
final class QuickLookPresenter: NSObject, QLPreviewPanelDataSource {
    private var url: URL?

    func show(url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        NSApp.activate(ignoringOtherApps: true)
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
