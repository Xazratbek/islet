import AppKit
import SwiftUI

/// Owns the island panel: places it over the notch, toggles click-through based on the pointer,
/// opens on hover, expands to the Shelf when files are dragged toward the notch, and turns
/// trackpad swipes / scrolls over the island into track skips and volume changes.
@MainActor
final class IslandWindowController {
    private static let panelSize = CGSize(width: 820, height: 400)

    private let model: AppModel
    private let panel: IslandPanel
    private var screen: NSScreen?
    private var monitors: [Any] = []
    private var hoverTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var dragPasteboardCount = NSPasteboard(name: .drag).changeCount
    private var isDraggingContent = false

    // Scroll gesture state
    private enum ScrollMode { case undecided, swipe, volume }
    private var scrollX: CGFloat = 0
    private var scrollY: CGFloat = 0
    private var scrollMode: ScrollMode = .undecided
    private var didSwipe = false
    private var isScrolling = false

    private var state: NotchStateManager { model.state }
    private var settings: AppSettings { model.settings }

    init(model: AppModel) {
        self.model = model
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize))

        let hosting = NSHostingView(rootView: IslandRootView().environment(model))
        hosting.sizingOptions = []
        panel.contentView = hosting

        relayout()
        panel.orderFrontRegardless()
        installMouseMonitors()
        observeEnvironment()
        observeSettings()
        observeKeyNeeds()
        observeLockState()
    }

    private let baseLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
    private lazy var skyLight: SkyLightLockScreen? = SkyLightLockScreen()
    private var isOnLockScreen = false

    /// Shows the island over the screen saver (shielding level) and over the REAL secure lock
    /// screen (via SkyLight — see `SkyLightLockScreen`). Both are gated on `showOnLockScreen`.
    private func observeLockState() {
        let center = DistributedNotificationCenter.default()
        let raise: [Notification.Name] = [.init("com.apple.screensaver.didstart"), .init("com.apple.screenIsLocked")]
        let lower: [Notification.Name] = [.init("com.apple.screensaver.didstop"), .init("com.apple.screenIsUnlocked")]
        for name in raise {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterLockScreen() }
            }
        }
        for name in lower {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.exitLockScreen() }
            }
        }
    }

    private func enterLockScreen() {
        guard settings.showOnLockScreen else { return }
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        panel.orderFrontRegardless()
        // Only the SkyLight space pierces the genuine secure lock screen; the shielding level
        // above covers the screen saver. Delegate the window a moment after the lock settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.settings.showOnLockScreen, SkyLightLockScreen.isScreenLocked() else { return }
            self.skyLight?.add(self.panel)
            self.isOnLockScreen = true
            self.panel.orderFrontRegardless()
        }
    }

    private func exitLockScreen() {
        if isOnLockScreen {
            skyLight?.remove(panel)
            isOnLockScreen = false
        }
        panel.level = baseLevel
        panel.orderFrontRegardless()
    }

    // MARK: - Placement

    private func targetScreen() -> NSScreen? {
        switch settings.displayChoice {
        case .automatic:
            NSScreen.screens.first(where: \.hasNotch) ?? NSScreen.screens.first
        case .primary:
            NSScreen.screens.first
        }
    }

    private func relayout() {
        guard let screen = targetScreen() else { return }
        self.screen = screen
        state.hasNotch = screen.hasNotch
        state.notchSize = screen.notchSize

        let size = Self.panelSize
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(frame, display: true)

        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if settings.showOverFullscreen { behavior.insert(.fullScreenAuxiliary) }
        panel.collectionBehavior = behavior
        panel.orderFrontRegardless()
    }

    private func observeEnvironment() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.relayout() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleSpaceChange() }
        }
    }

    /// After a space switch the panel can briefly stall or render a half-frame. Re-pin it to the
    /// notch, re-assert its level, and force an immediate redraw so it comes back without a lag.
    private func handleSpaceChange() {
        panel.orderFrontRegardless()
        panel.invalidateShadow()
        if let hosting = panel.contentView {
            hosting.needsDisplay = true
            hosting.displayIfNeeded()
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.displayChoice
            _ = settings.showOverFullscreen
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.relayout()
                self?.observeSettings()
            }
        }
    }

    /// The panel may take keyboard focus only while the To-Do tab (with its text field) is open.
    private func observeKeyNeeds() {
        let needsKey = withObservationTracking {
            state.presentation == .expanded && state.selectedTab == .todo
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeKeyNeeds() }
        }
        panel.allowsKey = needsKey
        if !needsKey && panel.isKeyWindow { giveUpKeyFocus() }
    }

    /// Hands keyboard focus back to the app the user was in.
    private func giveUpKeyFocus() {
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.orderFrontRegardless()
        NSWorkspace.shared.frontmostApplication?.activate()
    }

    // MARK: - Geometry (screen coordinates)

    private func rect(for size: CGSize) -> NSRect {
        guard let screen else { return .zero }
        return NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    private var notchRect: NSRect {
        rect(for: state.notchSize)
    }

    private var islandRect: NSRect {
        rect(for: state.layout(for: state.presentation).size)
    }

    // MARK: - Mouse tracking

    private func installMouseMonitors() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event, isLocal: false) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask.union(.scrollWheel), handler: { [weak self] event in
            MainActor.assumeIsolated { () -> NSEvent? in
                if event.type == .scrollWheel {
                    return self?.handleScroll(event) == true ? nil : event
                }
                self?.handle(event, isLocal: true)
                return event
            }
        }) {
            monitors.append(local)
        }
    }

    private func handle(_ event: NSEvent, isLocal: Bool) {
        let location = NSEvent.mouseLocation

        switch event.type {
        case .leftMouseDown:
            dragPasteboardCount = NSPasteboard(name: .drag).changeCount
            isDraggingContent = false
            if !isLocal, state.isOpen, !islandRect.contains(location) {
                state.collapse()
            }
        case .leftMouseUp:
            if isDraggingContent {
                isDraggingContent = false
                state.isDropTargeted = false
            }
        case .leftMouseDragged:
            if !isDraggingContent, NSPasteboard(name: .drag).changeCount != dragPasteboardCount {
                isDraggingContent = true
            }
        default:
            break
        }

        updatePointer(at: location)
    }

    private func updatePointer(at location: NSPoint) {
        let island = islandRect
        let hitRect = island.union(notchRect).insetBy(dx: -2, dy: -2)
        let inside = hitRect.contains(location)

        if isDraggingContent && settings.shelfEnabled {
            let dropZone = notchRect.insetBy(dx: -60, dy: -40).union(island)
            let nearNotch = dropZone.contains(location)
            panel.ignoresMouseEvents = !nearNotch
            if nearNotch && !state.isExpanded {
                state.expand(tab: .shelf)
                performHaptic()
            }
            return
        }

        panel.ignoresMouseEvents = !inside
        if state.isHovering != inside { state.isHovering = inside }

        if inside {
            closeTask?.cancel()
            closeTask = nil
            guard !isScrolling, !state.isOpen, settings.openOnHover, state.allowsHoverExpand, hoverTask == nil else { return }
            let delay = settings.hoverDelay
            hoverTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                self.hoverTask = nil
                guard self.state.isHovering, self.state.allowsHoverExpand else { return }
                if self.state.canPeek { self.state.peek() } else { self.state.expand() }
            }
        } else {
            hoverTask?.cancel()
            hoverTask = nil
            // Typing in the To-Do field keeps the island open until a click elsewhere.
            guard state.isOpen, settings.closeOnMouseExit, closeTask == nil, !panel.isKeyWindow else { return }
            closeTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(280))
                guard let self, !Task.isCancelled else { return }
                self.closeTask = nil
                if !self.state.isHovering && !self.isDraggingContent { self.state.collapse() }
            }
        }
    }

    // MARK: - Gestures

    /// Two-finger swipe left/right skips tracks; vertical scroll changes volume. The gesture locks
    /// into ONE mode early and keeps it, so a volume scroll never flips into a track skip. While a
    /// gesture is active the hover mini-player is suppressed, so feedback shows as the compact HUD
    /// instead of a big overlay card.
    /// Returns true when the event was used (so it doesn't scroll island content).
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard state.isHovering, !state.isExpanded, !state.isFaceSetupActive else { return false }
        guard settings.swipeGestures || settings.scrollVolume else { return false }
        if event.momentumPhase != [] { return true }

        if event.phase == .began || event.phase == .mayBegin {
            scrollX = 0
            scrollY = 0
            didSwipe = false
            scrollMode = .undecided
            isScrolling = true
            hoverTask?.cancel()
            hoverTask = nil
            state.collapsePeek()   // operate on the compact island, not a big peek card
        }

        // Normalize to finger direction: x < 0 = fingers moved left, y > 0 = fingers moved up.
        let inverted = event.isDirectionInvertedFromDevice
        let dx = inverted ? event.scrollingDeltaX : -event.scrollingDeltaX
        let dy = inverted ? -event.scrollingDeltaY : event.scrollingDeltaY

        if !event.hasPreciseScrollingDeltas {
            // Mouse wheel: one notch = one volume step.
            guard settings.scrollVolume, dy != 0 else { return false }
            model.hud.adjustVolume(by: dy > 0 ? 1 / 32 : -1 / 32)
            return true
        }

        scrollX += dx
        scrollY += dy

        // Decide the mode once, after enough movement to tell the axes apart, then stick with it.
        if scrollMode == .undecided, abs(scrollX) + abs(scrollY) > 14 {
            let horizontal = abs(scrollX) > abs(scrollY) * 1.4
            if horizontal, settings.swipeGestures, model.nowPlaying.hasMedia {
                scrollMode = .swipe
            } else if settings.scrollVolume {
                scrollMode = .volume
            } else if settings.swipeGestures, model.nowPlaying.hasMedia {
                scrollMode = .swipe
            }
        }

        switch scrollMode {
        case .swipe:
            if !didSwipe, abs(scrollX) > 48 {
                didSwipe = true
                scrollX < 0 ? model.nowPlaying.nextTrack() : model.nowPlaying.previousTrack()
                performHaptic()
            }
        case .volume:
            let step: CGFloat = 14
            while abs(scrollY) >= step {
                model.hud.adjustVolume(by: scrollY > 0 ? 1 / 32 : -1 / 32)
                scrollY -= scrollY > 0 ? step : -step
            }
        case .undecided:
            break
        }

        if event.phase == .ended || event.phase == .cancelled {
            scrollX = 0
            scrollY = 0
            scrollMode = .undecided
            isScrolling = false
        }
        return true
    }

    private func performHaptic() {
        guard settings.hapticFeedback else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }
}
