import SwiftUI

/// Hovering the compact music activity opens this mini player: artwork, title, progress and
/// transport controls. Clicking its background opens the full island.
struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.islandNamespace) private var namespace
    let layout: IslandLayout

    var body: some View {
        let nowPlaying = model.nowPlaying
        let tint = model.settings.tintFromArtwork ? nowPlaying.artworkColor : .white

        VStack(spacing: 0) {
            Color.clear.frame(height: model.state.notchSize.height + 2)

            if let info = nowPlaying.info {
                HStack(spacing: 12) {
                    CompactArtwork(image: nowPlaying.artwork, bundleID: info.bundleID, size: 50)
                        .islandMatched("artwork", in: namespace)
                        .shadow(color: tint.opacity(info.isPlaying ? 0.35 : 0.1), radius: 10)
                        .onTapGesture { nowPlaying.openSourceApp() }
                        .help("Open \(info.bundleID.map(AppInfo.name(for:)) ?? "player")")

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            MarqueeText(text: info.title, font: .system(size: 14, weight: .semibold), height: 18, hugsContent: true)
                            if info.isExplicit { ExplicitBadge() }
                            Spacer(minLength: 0)
                        }
                        Text(info.artist.isEmpty ? info.album : info.artist)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }

                    if model.settings.showVisualizer {
                        MusicVisualizer(isPlaying: info.isPlaying, color: tint, barCount: 5, height: 18, barWidth: 3)
                            .islandMatched("visualizer", in: namespace)
                    }
                }
                .frame(height: 50)

                PlaybackProgress(info: info, tint: tint)
                    .padding(.top, 12)

                MiniPlayerControls(info: info)
                    .padding(.top, 6)
            }
        }
        .padding(.horizontal, 20)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .overlay(alignment: .top) {
            if let hud = model.state.overlayHUD {
                OverlayHUDRow(hud: hud, layout: layout)
                    .frame(height: model.state.notchSize.height)
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.2), value: model.state.overlayHUD == nil)
        .contentShape(Rectangle())
        .onTapGesture { model.state.expand(tab: .home) }
    }
}

private struct MiniPlayerControls: View {
    @Environment(AppModel.self) private var model
    let info: NowPlayingInfo

    var body: some View {
        let nowPlaying = model.nowPlaying
        HStack(spacing: 0) {
            leadingButton
            Spacer(minLength: 0)
            Button { nowPlaying.previousTrack() } label: {
                Image(systemName: "backward.fill").font(.system(size: 17, weight: .semibold))
            }
            .buttonStyle(IslandIconButtonStyle(size: 40, cornerRadius: 12))
            Spacer(minLength: 0)
            Button { nowPlaying.togglePlayPause() } label: {
                Image(systemName: info.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 23, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace.downUp))
            }
            .buttonStyle(IslandIconButtonStyle(size: 46, cornerRadius: 13))
            Spacer(minLength: 0)
            Button { nowPlaying.nextTrack() } label: {
                Image(systemName: "forward.fill").font(.system(size: 17, weight: .semibold))
            }
            .buttonStyle(IslandIconButtonStyle(size: 40, cornerRadius: 12))
            Spacer(minLength: 0)
            OutputDeviceMenu(size: 36)
        }
    }

    /// Favorite star for Music; other players have no "like" API, so show their icon to open them.
    @ViewBuilder
    private var leadingButton: some View {
        let nowPlaying = model.nowPlaying
        if nowPlaying.supportsFavorite {
            let isFavorite = nowPlaying.isFavorite == true
            Button { nowPlaying.toggleFavorite() } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isFavorite ? Color.white : Color.white.opacity(0.6))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(IslandIconButtonStyle(size: 36, cornerRadius: 11))
            .help(isFavorite ? "Remove from Favorites" : "Favorite")
        } else {
            Button { nowPlaying.openSourceApp() } label: {
                AppIconView(bundleID: info.bundleID, size: 20)
            }
            .buttonStyle(IslandIconButtonStyle(size: 36, cornerRadius: 11))
            .help("Open \(info.bundleID.map(AppInfo.name(for:)) ?? "player")")
        }
    }
}
