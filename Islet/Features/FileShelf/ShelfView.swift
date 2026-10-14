import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct ShelfView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shelf = model.shelf
        HStack(spacing: 12) {
            if shelf.items.isEmpty {
                DropPlaceholder(isTargeted: model.state.isDropTargeted)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(shelf.items) { item in
                            ShelfItemView(item: item)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shelf.items)
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
                .frame(maxWidth: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.white.opacity(model.state.isDropTargeted ? 0.4 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                }
            }

            ShelfActions()
                .frame(width: 112)
        }
    }
}

private struct DropPlaceholder: View {
    let isTargeted: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(.white.opacity(isTargeted ? 0.55 : 0.2), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(isTargeted ? 0.08 : 0.02)))
            .overlay {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 22, weight: .medium))
                        .symbolEffect(.bounce, value: isTargeted)
                    Text("Drop files here")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Files stay on the shelf until you drag them out")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .foregroundStyle(.white.opacity(isTargeted ? 0.95 : 0.65))
            }
            .animation(.smooth(duration: 0.2), value: isTargeted)
    }
}

private struct ShelfItemView: View {
    @Environment(AppModel.self) private var model
    let item: ShelfItem
    @State private var isHovering = false

    var body: some View {
        let shelf = model.shelf
        VStack(spacing: 5) {
            FileThumbnail(url: item.url, size: 54)
            Text(item.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(width: 76, height: 26, alignment: .top)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(isHovering ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if isHovering {
                Button {
                    shelf.remove(item)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -2)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .onHover { isHovering = $0 }
        .onDrag {
            shelf.didDragOut(item)
            return NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
        }
        .onTapGesture(count: 2) { shelf.open(item) }
        .contextMenu {
            Button("Open") { shelf.open(item) }
            Button("Quick Look") { shelf.quickLook(item) }
            Button("Show in Finder") { shelf.reveal([item]) }
            Button("Copy") { shelf.copyToPasteboard([item]) }
            Button("AirDrop") { shelf.airDrop([item.url]) }
            Divider()
            Button("Remove from Shelf", role: .destructive) { shelf.remove(item) }
        }
        .help(item.path)
    }
}

private struct ShelfActions: View {
    @Environment(AppModel.self) private var model
    @State private var isAirDropTargeted = false

    var body: some View {
        let shelf = model.shelf
        let urls = shelf.items.map(\.url)
        VStack(spacing: 8) {
            Button {
                shelf.airDrop(urls)
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: SymbolPicker.first("airdrop", "dot.radiowaves.up.forward"))
                        .font(.system(size: 20, weight: .medium))
                        .symbolEffect(.bounce, value: isAirDropTargeted)
                    Text("AirDrop")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundStyle(isAirDropTargeted ? .white : .blue)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(isAirDropTargeted ? Color.blue : Color.blue.opacity(0.15))
                )
            }
            .buttonStyle(PressScaleButtonStyle())
            .disabled(urls.isEmpty && !isAirDropTargeted)
            .onDrop(of: [.fileURL], isTargeted: $isAirDropTargeted) { providers in
                Self.loadURLs(providers) { shelf.airDrop($0) }
                return true
            }
            .help("Drop files here to AirDrop them")

            HStack(spacing: 4) {
                ShareLink(items: urls) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IslandIconButtonStyle(size: 28))
                .disabled(urls.isEmpty)
                .help("Share")

                Button { shelf.zipAll() } label: {
                    Image(systemName: shelf.isZipping ? "hourglass" : "doc.zipper")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IslandIconButtonStyle(size: 28))
                .disabled(urls.isEmpty || shelf.isZipping)
                .help("Compress all to .zip")

                Button { shelf.clear() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(IslandIconButtonStyle(size: 28))
                .disabled(urls.isEmpty)
                .help("Clear shelf")
            }
        }
    }

    private static func loadURLs(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let collector = URLCollector()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { collector.append(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated { completion(collector.urls) }
        }
    }
}

private final class URLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        storage.append(url)
        lock.unlock()
    }

    var urls: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

struct FileThumbnail: View {
    let url: URL
    var size: CGFloat = 54
    @State private var thumbnail: NSImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: size, height: size),
                scale: 2,
                representationTypes: .thumbnail
            )
            if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                thumbnail = representation.nsImage
            }
        }
    }
}
