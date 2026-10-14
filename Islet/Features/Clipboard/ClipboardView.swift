import SwiftUI

struct ClipboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let clipboard = model.clipboard
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Clipboard", systemImage: "doc.on.clipboard")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Text("\(clipboard.items.count)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                if clipboard.items.contains(where: { !$0.isPinned }) {
                    Button("Clear") { clipboard.clearUnpinned() }
                        .buttonStyle(IslandPillButtonStyle())
                        .controlSize(.small)
                }
            }

            if clipboard.items.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 22))
                    Text("Copy something — it will appear here")
                        .font(.system(size: 12))
                }
                .foregroundStyle(.white.opacity(0.45))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(clipboard.items) { item in
                            ClipboardCard(item: item)
                        }
                    }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: clipboard.items.map(\.id))
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct ClipboardCard: View {
    @Environment(AppModel.self) private var model
    let item: ClipboardItem
    @State private var isHovering = false
    @State private var showCopied = false

    var body: some View {
        let clipboard = model.clipboard
        VStack(alignment: .leading, spacing: 6) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: 4) {
                if let source = item.sourceBundleID {
                    AppIconView(bundleID: source, size: 13)
                }
                Text(shortRelativeTime(item.date))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer(minLength: 0)
                if item.isPinned {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.yellow)
                }
            }
        }
        .padding(9)
        .frame(width: 136, height: 108)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(.white.opacity(isHovering ? 0.13 : 0.07))
        )
        // Clip so a wide image can never spill onto the neighbouring card.
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if isHovering {
                HStack(spacing: 2) {
                    smallButton(item.isPinned ? "pin.slash.fill" : "pin.fill") { clipboard.togglePin(item) }
                    smallButton("trash.fill") { clipboard.remove(item) }
                }
                .padding(4)
                .transition(.opacity)
            }
        }
        .overlay {
            if showCopied {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(.black.opacity(0.65))
                    .overlay {
                        Label("Copied", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                    .transition(.opacity)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovering)
        .onTapGesture { copy() }
        .help("Click to copy")
    }

    @ViewBuilder
    private var content: some View {
        switch item.kind {
        case .text:
            Text(item.text ?? "")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(5)
        case .image:
            if let image = model.clipboard.image(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 118, height: 66)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                Image(systemName: "photo").foregroundStyle(.white.opacity(0.5))
            }
        case .files:
            HStack(spacing: 8) {
                if let first = item.filePaths?.first {
                    FileThumbnail(url: URL(fileURLWithPath: first), size: 36)
                }
                Text(item.preview)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(3)
            }
        }
    }

    private func smallButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.black.opacity(0.55)))
        }
        .buttonStyle(.plain)
    }

    private func copy() {
        model.clipboard.copy(item)
        withAnimation(.easeOut(duration: 0.15)) { showCopied = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.9))
            withAnimation(.easeOut(duration: 0.2)) { showCopied = false }
            if model.settings.clipboardPasteOnSelect { model.state.collapse() }
        }
    }
}
