import AppKit

/// Finder right-click → Services → "Add to Island Shelf" (declared under NSServices in Info.plist).
@MainActor
final class ShelfServicesProvider: NSObject {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    @objc func addToShelf(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else {
            error.pointee = "No files to add" as NSString
            return
        }
        model.shelf.add(urls: urls)
        model.state.expand(tab: .shelf)
    }
}
