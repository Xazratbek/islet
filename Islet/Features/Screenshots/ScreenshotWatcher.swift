import AppKit

/// Spots new screenshots through Spotlight (`kMDItemIsScreenCapture`), wherever they're saved.
@MainActor
final class ScreenshotWatcher: NSObject {
    var onScreenshot: ((ScreenshotItem) -> Void)?

    private var query: NSMetadataQuery?
    private var startDate = Date()
    private var seen = Set<String>()

    func start() {
        guard query == nil else { return }
        startDate = Date()
        let query = NSMetadataQuery()
        query.predicate = NSPredicate(format: "kMDItemIsScreenCapture == 1")
        query.searchScopes = [NSMetadataQueryUserHomeScope]
        query.notificationBatchingInterval = 0.2
        NotificationCenter.default.addObserver(self, selector: #selector(queryUpdated(_:)), name: .NSMetadataQueryDidUpdate, object: query)
        query.start()
        self.query = query
    }

    func stop() {
        query?.stop()
        if let query { NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: query) }
        query = nil
    }

    @objc private func queryUpdated(_ notification: Notification) {
        let added = notification.userInfo?[NSMetadataQueryUpdateAddedItemsKey] as? [NSMetadataItem] ?? []
        let changed = notification.userInfo?[NSMetadataQueryUpdateChangedItemsKey] as? [NSMetadataItem] ?? []
        for item in added + changed {
            guard let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                  !seen.contains(path),
                  !URL(fileURLWithPath: path).lastPathComponent.hasPrefix("."),
                  FileManager.default.fileExists(atPath: path) else { continue }
            let created = item.value(forAttribute: NSMetadataItemFSCreationDateKey) as? Date ?? Date()
            guard created > startDate.addingTimeInterval(-2), Date().timeIntervalSince(created) < 60 else { continue }
            seen.insert(path)
            onScreenshot?(ScreenshotItem(url: URL(fileURLWithPath: path), date: created))
        }
    }
}
