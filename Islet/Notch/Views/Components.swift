import SwiftUI

// MARK: - Transitions

private struct BlurFade: ViewModifier {
    let amount: Double
    var blur: Double = 8
    var scale: Double = 0.92

    func body(content: Content) -> some View {
        content
            .blur(radius: (1 - amount) * blur)
            .opacity(amount)
            .scaleEffect(scale + (1 - scale) * amount, anchor: .top)
    }
}

extension AnyTransition {
    /// Content morph inside the island: new content focuses in (blur → sharp, slight grow from the
    /// notch) just after the shape starts moving; old content dissolves quickly so the two never fight.
    static var island: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: BlurFade(amount: 0), identity: BlurFade(amount: 1))
                .animation(.spring(response: 0.42, dampingFraction: 0.95).delay(0.06)),
            removal: .modifier(active: BlurFade(amount: 0, blur: 6, scale: 0.96), identity: BlurFade(amount: 1, blur: 6, scale: 0.96))
                .animation(.easeOut(duration: 0.13))
        )
    }
}

extension Animation {
    /// Growing into an activity: soft spring with a hint of overshoot, like the iPhone island.
    static let islandOpen = Animation.spring(response: 0.5, dampingFraction: 0.77)
    /// Settling back into the notch: critically damped so it never pops past the hardware edge.
    static let islandClose = Animation.spring(response: 0.42, dampingFraction: 0.94)
}

extension EnvironmentValues {
    /// Shared by island content so artwork can morph between compact, mini player and expanded.
    @Entry var islandNamespace: Namespace.ID?
}

extension View {
    @ViewBuilder
    func islandMatched(_ id: String, in namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: id, in: namespace)
        } else {
            self
        }
    }
}

// MARK: - Layout helpers

/// Lays out content on both sides of the hardware notch (compact activities).
struct CompactRow<Leading: View, Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let notch = model.state.notchSize
        let inset: CGFloat = 11
        HStack(spacing: 0) {
            leading
                .frame(width: max(0, layout.sideWidth - inset - 4), alignment: .leading)
                .padding(.leading, inset)
            Spacer(minLength: notch.width + 8)
            trailing
                .frame(width: max(0, layout.sideWidth - inset - 4), alignment: .trailing)
                .padding(.trailing, inset)
        }
        .frame(width: layout.size.width, height: notch.height)
    }
}

/// Reserves the strip under the hardware notch and places banner content beneath it.
struct BannerContainer<Content: View>: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: model.state.notchSize.height)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, layout.topRadius + 14)
                .padding(.bottom, 12)
        }
    }
}

// MARK: - Small views

struct AppIconView: View {
    let bundleID: String?
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let bundleID, let icon = AppInfo.icon(for: bundleID) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(size * 0.12)
            }
        }
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: size)
    }
}

struct ProgressCapsule: View {
    let value: Double
    var tint: Color = .white
    var track: Color = .white.opacity(0.18)

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(tint)
                    .frame(width: max(geometry.size.height, geometry.size.width * min(max(value, 0), 1)))
                    .opacity(value <= 0.001 ? 0 : 1)
            }
        }
        .animation(.smooth(duration: 0.18), value: value)
    }
}

struct BatteryGlyph: View {
    let level: Int
    var isCharging = false
    var isLowPower = false

    private var fill: Color {
        if isCharging { return .green }
        if isLowPower { return .yellow }
        if level <= 20 { return .red }
        return .white
    }

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .stroke(.white.opacity(0.45), lineWidth: 1)
                    .frame(width: 24, height: 12)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(fill)
                    .frame(width: max(2, 20 * CGFloat(min(max(level, 0), 100)) / 100), height: 8)
                    .padding(.leading, 2)
                if isCharging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 7.5, weight: .black))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 1)
                        .frame(width: 24)
                }
            }
            RoundedRectangle(cornerRadius: 1)
                .fill(.white.opacity(0.45))
                .frame(width: 1.5, height: 4)
        }
    }
}

/// iPhone-style animated bars shown next to the notch while music plays.
struct EqualizerBars: View {
    let isPlaying: Bool
    var color: Color = .white
    var barCount = 4
    var height: CGFloat = 14
    var barWidth: CGFloat = 2.8
    /// Real spectrum bands (0…1). When nil the bars are simulated.
    var levels: [Float]?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !isPlaying)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: barWidth * 0.75) {
                ForEach(0..<barCount, id: \.self) { index in
                    let level = isPlaying ? (Self.band(levels, bar: index, of: barCount) ?? Self.level(at: time, bar: index)) : 0.22
                    Capsule()
                        .fill(color.gradient)
                        .frame(width: barWidth, height: max(barWidth, height * level))
                }
            }
            .frame(height: height)
            .animation(.smooth(duration: 0.4), value: isPlaying)
            .animation(.linear(duration: 0.08), value: levels)
        }
    }

    private static func band(_ levels: [Float]?, bar: Int, of count: Int) -> Double? {
        guard let levels, !levels.isEmpty else { return nil }
        let index = min(levels.count - 1, bar * levels.count / max(count, 1))
        return 0.2 + 0.8 * Double(levels[index])
    }

    /// Layered sines at unrelated frequencies: continuous, organic motion with no sudden jumps.
    private static func level(at time: Double, bar: Int) -> Double {
        let phase = Double(bar) * 1.7
        let wave = sin(time * 6.8 + phase) * 0.5
            + sin(time * 10.4 + phase * 2.1) * 0.3
            + sin(time * 4.1 + phase * 0.6) * 0.2
        return 0.26 + 0.74 * (wave + 1) / 2
    }
}

/// Equalizer that follows the real audio spectrum when available.
struct MusicVisualizer: View {
    @Environment(AppModel.self) private var model
    let isPlaying: Bool
    var color: Color = .white
    var barCount = 4
    var height: CGFloat = 14
    var barWidth: CGFloat = 2.8

    var body: some View {
        let levels = model.spectrum.levels
        EqualizerBars(isPlaying: isPlaying, color: color, barCount: barCount, height: height, barWidth: barWidth, levels: levels.isEmpty ? nil : levels)
    }
}

/// Single-line text that scrolls horizontally when it doesn't fit.
struct MarqueeText: View {
    private let label: Text
    private let height: CGFloat
    private let alignment: Alignment
    private let hugsContent: Bool

    @State private var textWidth: CGFloat = 0

    /// `hugsContent` keeps short text at its natural width so trailing views (badges) sit right after it.
    init(text: String, font: Font = .system(size: 13, weight: .semibold), color: Color = .white, height: CGFloat = 18,
         alignment: Alignment = .leading, hugsContent: Bool = false) {
        self.init(Text(text).font(font).foregroundStyle(color), height: height, alignment: alignment, hugsContent: hugsContent)
    }

    init(_ label: Text, height: CGFloat = 18, alignment: Alignment = .leading, hugsContent: Bool = false) {
        self.label = label
        self.height = height
        self.alignment = alignment
        self.hugsContent = hugsContent
    }

    var body: some View {
        GeometryReader { geometry in
            let available = geometry.size.width
            let overflows = textWidth > available + 1
            let gap: CGFloat = 36
            let speed: CGFloat = 30
            let pause: Double = 3
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !overflows)) { context in
                let cycle = Double((textWidth + gap) / speed) + pause
                let time = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: max(cycle, 0.1))
                let offset = time < pause ? 0 : -CGFloat(time - pause) * speed
                HStack(spacing: gap) {
                    line
                    if overflows { line }
                }
                .offset(x: overflows ? offset : 0)
                .frame(width: available, alignment: overflows ? .leading : alignment)
            }
            .clipped()
            .mask {
                if overflows {
                    LinearGradient(
                        stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                        startPoint: .leading, endPoint: .trailing
                    )
                } else {
                    Rectangle()
                }
            }
        }
        .frame(maxWidth: hugsContent && textWidth > 0 ? ceil(textWidth) : nil)
        .frame(height: height)
        .background {
            line
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
        }
    }

    private var line: some View {
        label
            .lineLimit(1)
            .fixedSize()
    }
}

/// The "E" tag Apple Music shows next to explicit tracks.
struct ExplicitBadge: View {
    var body: some View {
        Text("E")
            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
            .foregroundStyle(.black.opacity(0.85))
            .frame(width: 12, height: 12)
            .background(RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(.white.opacity(0.55)))
    }
}

struct PulsingRings: View {
    let color: Color
    @State private var animate = false

    var body: some View {
        ZStack {
            ForEach(0..<2, id: \.self) { index in
                Circle()
                    .stroke(color.opacity(0.7), lineWidth: 2)
                    .scaleEffect(animate ? 1.55 : 1)
                    .opacity(animate ? 0 : 0.9)
                    .animation(
                        .easeOut(duration: 1.6).repeatForever(autoreverses: false).delay(Double(index) * 0.8),
                        value: animate
                    )
            }
        }
        .onAppear { animate = true }
    }
}

// MARK: - Button styles

struct IslandIconButtonStyle: ButtonStyle {
    var size: CGFloat = 30
    /// nil draws the hover highlight as a circle.
    var cornerRadius: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        HoverButtonBody(configuration: configuration, size: size, cornerRadius: cornerRadius ?? size / 2)
    }

    private struct HoverButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let size: CGFloat
        let cornerRadius: CGFloat
        @State private var isHovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            configuration.label
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(shape.fill(.white.opacity(configuration.isPressed ? 0.22 : (isHovering ? 0.11 : 0))))
                .scaleEffect(configuration.isPressed ? 0.88 : 1)
                .animation(.spring(response: 0.25, dampingFraction: 0.65), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.15), value: isHovering)
                .contentShape(shape)
                .onHover { isHovering = $0 }
        }
    }
}

struct IslandPillButtonStyle: ButtonStyle {
    var tint: Color = .white.opacity(0.16)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint).opacity(configuration.isPressed ? 0.7 : 1))
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

struct CircleActionButton: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 38
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(color.gradient))
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

struct PressScaleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// Short relative time like "now", "4m", "2h".
func shortRelativeTime(_ date: Date, now: Date = .now) -> String {
    let seconds = Int(now.timeIntervalSince(date))
    if seconds < 60 { return "now" }
    if seconds < 3600 { return "\(seconds / 60)m" }
    if seconds < 86_400 { return "\(seconds / 3600)h" }
    return "\(seconds / 86_400)d"
}
