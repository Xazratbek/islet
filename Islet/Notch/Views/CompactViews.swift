import SwiftUI

struct CompactMusicView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.islandNamespace) private var namespace
    let layout: IslandLayout

    var body: some View {
        let nowPlaying = model.nowPlaying
        let tint = model.settings.tintFromArtwork ? nowPlaying.artworkColor : .white
        let showsTitle = layout.size.height > model.state.notchSize.height + 4

        VStack(spacing: 0) {
            CompactRow(layout: layout) {
                CompactArtwork(image: nowPlaying.artwork, bundleID: nowPlaying.info?.bundleID, size: showsTitle ? 23 : 22)
                    .islandMatched("artwork", in: namespace)
                    .scaleEffect(nowPlaying.isPlaying ? 1 : 0.85)
                    .animation(.spring(response: 0.35, dampingFraction: 0.6), value: nowPlaying.isPlaying)
            } trailing: {
                if model.settings.showVisualizer {
                    MusicVisualizer(isPlaying: nowPlaying.isPlaying, color: tint, height: 15)
                        .islandMatched("visualizer", in: namespace)
                } else {
                    Image(systemName: nowPlaying.isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }

            if showsTitle, let info = nowPlaying.info {
                CompactTrackLine(info: info, tint: tint)
                    .padding(.horizontal, 18)
                    .padding(.top, 1)
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { model.state.expand(tab: .home) }
    }
}

/// Under the notch: the current lyric line when synced lyrics are available (the island widens to
/// fit it, so it's shown in full with no scrolling), otherwise "♪ Title · Artist" scrolling.
private struct CompactTrackLine: View {
    @Environment(AppModel.self) private var model
    let info: NowPlayingInfo
    let tint: Color

    var body: some View {
        if model.settings.showLyrics, let lyric = model.lyrics.compactLine, !lyric.isEmpty {
            Text(lyric)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(tint.opacity(0.95))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)
                .id(lyric)
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .top).combined(with: .opacity)
                ))
                .animation(.smooth(duration: 0.3), value: lyric)
        } else {
            let note = Text(Image(systemName: "music.note")).foregroundStyle(tint.opacity(0.9))
            let title = Text(info.title).foregroundStyle(.white.opacity(0.82))
            let artist = Text(info.artist.isEmpty ? "" : "  ·  " + info.artist).foregroundStyle(.white.opacity(0.48))
            MarqueeText(
                Text("\(note)  \(title)\(artist)").font(.system(size: 12, weight: .medium)),
                height: 16,
                alignment: .center
            )
        }
    }
}

struct CompactArtwork: View {
    let image: NSImage?
    let bundleID: String?
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                AppIconView(bundleID: bundleID, size: size)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }
}

struct CompactTimerView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout

    var body: some View {
        let timer = model.timer
        CompactRow(layout: layout) {
            ZStack {
                Circle().stroke(.orange.opacity(0.25), lineWidth: 2.5)
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    Circle()
                        .trim(from: 0, to: 1 - timer.progress(at: context.date))
                        .stroke(.orange, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .frame(width: 16, height: 16)
        } trailing: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(TimerService.format(timer.remaining(at: context.date)))
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(timer.isPaused ? .orange.opacity(0.55) : .orange)
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.state.expand(tab: .timer) }
    }
}

struct CompactDownloadView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout

    var body: some View {
        let downloads = model.downloads
        CompactRow(layout: layout) {
            ZStack {
                Circle().stroke(.blue.opacity(0.25), lineWidth: 2.5)
                if let fraction = downloads.overallFraction {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.smooth(duration: 0.4), value: fraction)
                } else {
                    IndeterminateArc()
                }
                Image(systemName: "arrow.down")
                    .font(.system(size: 8.5, weight: .heavy))
                    .foregroundStyle(.blue)
            }
            .frame(width: 18, height: 18)
        } trailing: {
            Group {
                if let fraction = downloads.overallFraction {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .contentTransition(.numericText())
                        .animation(.smooth, value: Int(fraction * 100))
                } else {
                    Text(downloads.downloads.count > 1 ? "\(downloads.downloads.count)" : "···")
                }
            }
            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.blue)
        }
        .contentShape(Rectangle())
        .onTapGesture { downloads.revealFolder() }
        .help(downloads.title)
    }
}

private struct IndeterminateArc: View {
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}

/// Ongoing call: green phone + duration on the left, live bars and hang-up on the right.
struct CompactCallView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout

    var body: some View {
        let calls = model.calls
        VStack(spacing: 0) {
            CompactRow(layout: layout) {
                HStack(spacing: 5) {
                    Image(systemName: calls.ongoing?.isVideo == true ? "video.fill" : "phone.fill")
                        .font(.system(size: 11, weight: .semibold))
                    if let start = calls.ongoing?.startDate {
                        Text(start, style: .timer)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(.green)
            } trailing: {
                HStack(spacing: 7) {
                    EqualizerBars(isPlaying: true, color: .green, barCount: 3, height: 12, barWidth: 2.4)
                    Button {
                        calls.hangUp()
                    } label: {
                        Image(systemName: "phone.down.fill")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(.red))
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .help("End call")
                }
            }
            // Live captions (Settings › Voice) appear under the notch while people talk.
            if layout.size.height > model.state.notchSize.height + 4 {
                CallCaptionLine()
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { calls.showCallWindow() }
        .help(calls.ongoing?.caller ?? "Call")
    }
}

/// iPhone-style "screen is being recorded" indicator: a pulsing red dot + elapsed time.
struct CompactRecordingView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout
    @State private var blink = false

    var body: some View {
        CompactRow(layout: layout) {
            HStack(spacing: 6) {
                Circle()
                    .fill(.red)
                    .frame(width: 9, height: 9)
                    .opacity(blink ? 0.3 : 1)
                if let start = model.screenRecording.startedAt {
                    Text(start, style: .timer)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                }
            }
        } trailing: {
            Image(systemName: "record.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.red)
        }
        .onAppear {
            blink = false
            withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { blink = true }
        }
        .help("Screen is being recorded")
    }
}
