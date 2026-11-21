import SwiftUI
import Observation

/// Single source of truth for what the island shows. Transient activities go through a
/// priority queue (calls > unlock > meetings > notifications > HUD > battery > Bluetooth > Focus)
/// so competing events never stomp on each other.
@MainActor
@Observable
final class NotchStateManager {
    var notchSize = CGSize(width: 185, height: 32)
    var hasNotch = true
    var selectedTab: ExpandedTab = .home
    var isHovering = false
    var isDropTargeted = false
    private(set) var isExpanded = false
    private(set) var isPeeking = false
    private(set) var isFaceSetupActive = false
    private(set) var current: TransientActivity?
    /// Volume/brightness feedback drawn inside an open island instead of collapsing it.
    private(set) var overlayHUD: HUDActivity?

    @ObservationIgnored var compactProvider: () -> CompactActivity? = { nil }
    /// Rendered width of the current lyric line, when the compact music island should size to it.
    @ObservationIgnored var compactMusicLyricWidth: () -> CGFloat? = { nil }
    /// Rendered width of the text line under the notch for dictation / call captions, when shown.
    @ObservationIgnored var compactTextWidth: (CompactActivity) -> CGFloat? = { _ in nil }
    @ObservationIgnored private var queue: [(activity: TransientActivity, date: Date)] = []
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var overlayTask: Task<Void, Never>?
    @ObservationIgnored private let settings = AppSettings.shared

    var presentation: IslandPresentation {
        if let current, current.isSticky { return .transient(current) }
        if isFaceSetupActive { return .faceSetup }
        if let current { return .transient(current) }
        if isExpanded { return .expanded }
        if let compact = compactProvider() {
            return isPeeking && compact == .music ? .peek : .compact(compact)
        }
        return .closed
    }

    var allowsHoverExpand: Bool {
        guard !isFaceSetupActive else { return false }
        guard let current else { return true }
        return !current.blocksHoverExpand
    }

    /// Expanded or showing the hover mini player.
    var isOpen: Bool { isExpanded || isPeeking }

    /// Hovering the compact music activity opens the mini player instead of the full island.
    var canPeek: Bool {
        settings.hoverMiniPlayer && current == nil && !isExpanded && compactProvider() == .music
    }

    // MARK: - Expand / collapse

    func expand(tab: ExpandedTab? = nil) {
        if let tab, settings.isTabEnabled(tab) { selectedTab = tab }
        if !settings.isTabEnabled(selectedTab) { selectedTab = .home }
        if isPeeking { isPeeking = false }
        // Low-priority banners (HUD, battery, Focus…) give way when the user opens the island.
        if let current, !current.showsOverOpenIsland && !current.isSticky {
            dismissTask?.cancel()
            self.current = nil
        }
        isExpanded = true
    }

    func peek() {
        guard canPeek, !isPeeking else { return }
        isPeeking = true
    }

    func collapse() {
        if isPeeking { isPeeking = false }
        guard isExpanded else { return }
        isExpanded = false
        if current == nil { showNext() }
    }

    func toggle() {
        isOpen ? collapse() : expand()
    }

    /// Whether only the hover mini-player is showing (not an intentional expand).
    var isShowingPeek: Bool { isPeeking && !isExpanded }

    /// Collapses just the hover mini-player — used by scroll/swipe gestures so volume and track
    /// changes show as the compact HUD instead of a big overlay card.
    func collapsePeek() {
        guard isPeeking, !isExpanded else { return }
        isPeeking = false
        if current == nil { showNext() }
    }

    func beginFaceSetup() {
        collapse()
        isFaceSetupActive = true
    }

    func endFaceSetup() {
        isFaceSetupActive = false
        if current == nil { showNext() }
    }

    // MARK: - Transient activities

    func present(_ activity: TransientActivity) {
        if (isOpen || isFaceSetupActive) && !activity.isSticky && !activity.showsOverOpenIsland {
            if case .hud(let hud) = activity, isOpen {
                showOverlay(hud)
            } else if !activity.isDroppable {
                enqueue(activity)
            }
            return
        }
        if isFaceSetupActive && !activity.isSticky {
            enqueue(activity)
            return
        }
        guard let current else {
            show(activity)
            return
        }
        if current.group == activity.group {
            show(activity)
            return
        }
        if activity.priority >= current.priority && !current.isSticky {
            if !current.isDroppable { enqueue(current) }
            show(activity)
            return
        }
        if activity.priority > current.priority {
            enqueue(current)
            show(activity)
            return
        }
        if !activity.isDroppable { enqueue(activity) }
    }

    func dismissCurrent() {
        dismissTask?.cancel()
        current = nil
        showNext()
    }

    func dismiss(where predicate: (TransientActivity) -> Bool) {
        queue.removeAll { predicate($0.activity) }
        if let current, predicate(current) { dismissCurrent() }
    }

    private func show(_ activity: TransientActivity) {
        current = activity
        scheduleDismiss(after: activity.duration(settings), for: activity)
    }

    private func enqueue(_ activity: TransientActivity) {
        queue.removeAll { $0.activity.group == activity.group }
        queue.append((activity, Date()))
    }

    private func showNext() {
        guard current == nil else { return }
        queue.removeAll { entry in
            entry.activity.isDroppable || (!entry.activity.isSticky && Date().timeIntervalSince(entry.date) > 30)
        }
        let eligible = queue.indices.filter { index in
            let activity = queue[index].activity
            if activity.isSticky { return true }
            if isFaceSetupActive { return false }
            return !isOpen || activity.showsOverOpenIsland
        }
        guard let index = eligible.max(by: { lhs, rhs in
            let l = queue[lhs], r = queue[rhs]
            if l.activity.priority != r.activity.priority { return l.activity.priority < r.activity.priority }
            return l.date > r.date
        }) else { return }
        show(queue.remove(at: index).activity)
    }

    private func scheduleDismiss(after duration: TimeInterval?, for activity: TransientActivity) {
        dismissTask?.cancel()
        guard let duration else { return }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.expire(activity)
        }
    }

    private func expire(_ activity: TransientActivity) {
        guard current == activity else { return }
        if isHovering && activity.pausesOnHover {
            scheduleDismiss(after: 1, for: activity)
            return
        }
        dismissCurrent()
    }

    private func showOverlay(_ hud: HUDActivity) {
        overlayHUD = hud
        overlayTask?.cancel()
        overlayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.overlayHUD = nil
        }
    }

    // MARK: - Layout

    func layout(for presentation: IslandPresentation) -> IslandLayout {
        let notch = notchSize
        switch presentation {
        case .closed:
            let bump = isHovering && settings.hoverBump
            let visible = settings.idleStyle == .visible
            if !hasNotch {
                return IslandLayout(
                    size: CGSize(width: notch.width, height: bump || visible ? notch.height : 4),
                    topRadius: 6, bottomRadius: 12, showsShadow: false, isHidden: !(bump || visible)
                )
            }
            // "Visible pill" sits slightly proud of the hardware notch so the island reads as present.
            return IslandLayout(
                size: CGSize(
                    width: notch.width + (visible ? 24 : 0) + (bump ? 14 : 0),
                    height: notch.height + (visible ? 7 : 0) + (bump ? 3 : 0)
                ),
                topRadius: 6, bottomRadius: visible || bump ? 15 : 10, showsShadow: false
            )
        case .compact(.music):
            let lyricWidth = compactMusicLyricWidth()
            guard settings.showCompactTitle || lyricWidth != nil else { return compact(side: 52) }
            // When a lyric line is showing, the island grows horizontally to fit it (capped so it
            // never overflows the screen); otherwise it's the default title-strip width.
            let side: CGFloat = lyricWidth.map { min(330, max(66, ($0 + 44 - notch.width) / 2)) } ?? 66
            return IslandLayout(
                size: CGSize(width: notch.width + side * 2, height: notch.height + 26),
                topRadius: 8, bottomRadius: 22, sideWidth: side
            )
        case .compact(.timer):
            return compact(side: 64)
        case .compact(.download):
            return compact(side: 58)
        case .compact(.call):
            guard let width = compactTextWidth(.call) else { return compact(side: 76) }
            return textStrip(width: width, minSide: 76)
        case .compact(.dictation):
            guard let width = compactTextWidth(.dictation) else { return compact(side: 62) }
            return textStrip(width: width, minSide: 62)
        case .compact(.recording):
            return compact(side: 70)
        case .peek:
            return banner(width: 390, extra: 138, bottomRadius: 34)
        case .faceSetup:
            return IslandLayout(
                size: CGSize(width: max(392, notch.width + 170), height: notch.height + 372),
                topRadius: 14, bottomRadius: 44
            )
        case .transient(let activity):
            switch activity {
            case .hud:
                switch settings.hudStyle {
                case .island: return compact(side: 108)
                case .minimal:
                    return IslandLayout(
                        size: CGSize(width: notch.width + 40, height: notch.height + 10),
                        topRadius: 6, bottomRadius: 12
                    )
                case .classic: return banner(width: 320, extra: 50)
                }
            case .battery(.charging): return compact(side: 96)
            case .focus(let focus): return compact(side: min(150, max(96, CGFloat(focus.name.count) * 7 + 36)))
            case .bluetooth(let event) where event.battery != nil && event.connected:
                return banner(width: 430, extra: 92)
            case .battery, .bluetooth, .timerDone: return banner(width: 390, extra: 58)
            case .meeting: return banner(width: 420, extra: 62)
            case .notification: return banner(width: 450, extra: 80)
            case .call: return banner(width: 470, extra: 96)
            case .unlock(.unlocked):
                return FaceUnlockSettings.shared.originalStyle
                    ? IslandLayout(size: CGSize(width: notch.width + 40, height: notch.height + 150), topRadius: 10, bottomRadius: 40)
                    : compact(side: 46)
            case .unlock:
                return IslandLayout(
                    size: CGSize(width: notch.width + 40, height: notch.height + 150),
                    topRadius: 10, bottomRadius: 40
                )
            case .screenshot: return banner(width: 430, extra: 100)
            case .downloadDone: return banner(width: 410, extra: 62)
            }
        case .expanded:
            // The System tab carries per-fan sliders, so it needs a little more height.
            let extra: CGFloat = selectedTab == .system ? 236 : 178
            return banner(width: settings.expandedWidth, extra: extra, bottomRadius: 36)
        }
    }

    private func compact(side: CGFloat) -> IslandLayout {
        IslandLayout(
            size: CGSize(width: notchSize.width + side * 2, height: notchSize.height),
            topRadius: 6,
            bottomRadius: min(16, notchSize.height / 2),
            sideWidth: side
        )
    }

    /// Compact activity plus one line of text under the notch; widens to fit the text.
    private func textStrip(width: CGFloat, minSide: CGFloat) -> IslandLayout {
        let side = min(300, max(minSide, (width + 48 - notchSize.width) / 2))
        return IslandLayout(
            size: CGSize(width: notchSize.width + side * 2, height: notchSize.height + 26),
            topRadius: 8, bottomRadius: 22, sideWidth: side
        )
    }

    private func banner(width: CGFloat, extra: CGFloat, bottomRadius: CGFloat = 30) -> IslandLayout {
        IslandLayout(
            size: CGSize(width: max(width, notchSize.width + 160), height: notchSize.height + extra),
            topRadius: 14,
            bottomRadius: bottomRadius
        )
    }
}
