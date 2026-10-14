import SwiftUI

struct MediaPlayerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let nowPlaying = model.nowPlaying
        if let info = nowPlaying.info {
            let tint = model.settings.tintFromArtwork ? nowPlaying.artworkColor : .white
            HStack(spacing: 14) {
                LargeArtwork(image: nowPlaying.artwork, bundleID: info.bundleID, isPlaying: info.isPlaying, tint: tint)
                    .onTapGesture { nowPlaying.openSourceApp() }
                    .help("Open \(info.bundleID.map(AppInfo.name(for:)) ?? "player")")

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 5) {
                        MarqueeText(text: info.title, font: .system(size: 14.5, weight: .semibold), height: 19, hugsContent: true)
                        if info.isExplicit { ExplicitBadge() }
                        Spacer(minLength: 0)
                    }
                    Text(info.artist.isEmpty ? info.album : info.artist)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .padding(.top, 1)

                    Spacer(minLength: 4)
                    PlaybackProgress(info: info, tint: tint)
                    PlaybackControls(isPlaying: info.isPlaying)
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            EmptyMediaView(isAvailable: nowPlaying.isAvailable)
        }
    }
}

private struct LargeArtwork: View {
    @Environment(\.islandNamespace) private var namespace
    let image: NSImage?
    let bundleID: String?
    let isPlaying: Bool
    let tint: Color

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(colors: [.white.opacity(0.14), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)
                        Image(systemName: "music.note")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }
            .frame(width: 92, height: 92)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .islandMatched("artwork", in: namespace)
            .shadow(color: tint.opacity(isPlaying ? 0.45 : 0.15), radius: 14)

            if let bundleID {
                AppIconView(bundleID: bundleID, size: 26)
                    .shadow(color: .black.opacity(0.5), radius: 3)
                    .offset(x: 6, y: 6)
            }
        }
        .scaleEffect(isPlaying ? 1 : 0.9)
        .animation(.spring(response: 0.45, dampingFraction: 0.65), value: isPlaying)
        .contentShape(Rectangle())
    }
}

struct PlaybackProgress: View {
    @Environment(AppModel.self) private var model
    let info: NowPlayingInfo
    let tint: Color
    @State private var dragFraction: Double?
    @State private var isHovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let elapsed = info.elapsed(at: context.date)
            let fraction = dragFraction ?? (info.duration > 0 ? elapsed / info.duration : 0)
            HStack(spacing: 8) {
                Text(Self.format(dragFraction.map { $0 * info.duration } ?? elapsed))
                    .frame(width: 34, alignment: .leading)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule()
                            .fill(tint)
                            .frame(width: max(0, geometry.size.width * min(max(fraction, 0), 1)))
                    }
                    .frame(height: isHovering || dragFraction != nil ? 6 : 4)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                dragFraction = min(max(value.location.x / geometry.size.width, 0), 1)
                            }
                            .onEnded { _ in
                                if let dragFraction, info.duration > 0 {
                                    model.nowPlaying.seek(to: dragFraction * info.duration)
                                }
                                dragFraction = nil
                            }
                    )
                    .onHover { isHovering = $0 }
                    .animation(.smooth(duration: 0.15), value: isHovering)
                }
                .frame(height: 14)
                Text(info.duration > 0 ? "-" + Self.format(max(0, info.duration - elapsed)) : "--:--")
                    .frame(width: 38, alignment: .trailing)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.5))
        }
        .opacity(info.duration > 0 ? 1 : 0.4)
        .disabled(info.duration <= 0)
    }

    static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3600
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PlaybackControls: View {
    @Environment(AppModel.self) private var model
    let isPlaying: Bool

    var body: some View {
        let nowPlaying = model.nowPlaying
        HStack(spacing: 10) {
            Button { nowPlaying.previousTrack() } label: {
                Image(systemName: "backward.fill").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(IslandIconButtonStyle(size: 30))

            Button { nowPlaying.togglePlayPause() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace.downUp))
            }
            .buttonStyle(IslandIconButtonStyle(size: 36))

            Button { nowPlaying.nextTrack() } label: {
                Image(systemName: "forward.fill").font(.system(size: 14, weight: .semibold))
            }
            .buttonStyle(IslandIconButtonStyle(size: 30))

            Spacer(minLength: 0)
            OutputDeviceMenu()
        }
    }
}

struct OutputDeviceMenu: View {
    @Environment(AppModel.self) private var model
    var size: CGFloat = 28

    var body: some View {
        let audio = model.audio
        Menu {
            Section("Output") {
                ForEach(audio.outputDevices) { device in
                    Button {
                        audio.setDefaultOutput(device)
                    } label: {
                        if device.id == audio.defaultOutputID {
                            Label(device.name, systemImage: "checkmark")
                        } else {
                            Label(device.name, systemImage: device.symbol)
                        }
                    }
                }
            }
        } label: {
            Image(systemName: audio.defaultDevice?.symbol ?? "airplay.audio")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
        }
        .menuStyle(.button)
        .buttonStyle(IslandIconButtonStyle(size: size, cornerRadius: size > 30 ? size * 0.3 : nil))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(audio.defaultDevice?.name ?? "Audio output")
    }
}

private struct EmptyMediaView: View {
    let isAvailable: Bool

    private let players: [(name: String, bundleID: String)] = [
        ("Music", "com.apple.Music"),
        ("Spotify", "com.spotify.client"),
    ]

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom))
                Image(systemName: "music.note")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
            }
            .frame(width: 92, height: 92)

            VStack(alignment: .leading, spacing: 6) {
                Text("Nothing Playing")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(isAvailable ? "Play something in Music, Spotify or your browser." : "Now Playing is unavailable on this macOS version.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    ForEach(players.filter { AppInfo.url(for: $0.bundleID) != nil }, id: \.bundleID) { player in
                        Button {
                            AppInfo.open(bundleID: player.bundleID)
                        } label: {
                            HStack(spacing: 5) {
                                AppIconView(bundleID: player.bundleID, size: 15)
                                Text(player.name)
                            }
                        }
                        .buttonStyle(IslandPillButtonStyle())
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }
}
