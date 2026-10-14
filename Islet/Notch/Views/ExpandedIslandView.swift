import SwiftUI

struct ExpandedIslandView: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout

    var body: some View {
        let state = model.state
        VStack(spacing: 0) {
            ZStack {
                if let hud = state.overlayHUD {
                    OverlayHUDRow(hud: hud, layout: layout)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    ExpandedHeader(layout: layout)
                        .transition(.opacity)
                }
            }
            .frame(height: state.notchSize.height)
            .animation(.smooth(duration: 0.2), value: state.overlayHUD == nil)

            ZStack {
                tabContent(state.selectedTab)
                    .id(state.selectedTab)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, layout.topRadius + 12)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .animation(.smooth(duration: 0.25), value: state.selectedTab)
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: ExpandedTab) -> some View {
        switch tab {
        case .home: HomeTabView()
        case .shelf: ShelfView()
        case .clipboard: ClipboardView()
        case .notifications: NotificationListView()
        case .todo: TodoTabView()
        case .timer: TimerTabView()
        case .system: SystemStatsView()
        case .mirror: MirrorView()
        }
    }
}

private struct ExpandedHeader: View {
    @Environment(AppModel.self) private var model
    let layout: IslandLayout
    @Namespace private var tabNamespace

    var body: some View {
        let state = model.state
        let settings = model.settings
        let inset = layout.topRadius + 10
        let sideWidth = max(0, (layout.size.width - state.notchSize.width) / 2 - inset - 6)

        HStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(ExpandedTab.allCases.filter(settings.isTabEnabled)) { tab in
                    tabButton(tab, selected: state.selectedTab == tab)
                }
            }
            .frame(width: sideWidth, alignment: .leading)

            Spacer(minLength: state.notchSize.width)

            HStack(spacing: 8) {
                if model.nowPlaying.isPlaying && state.selectedTab != .home {
                    MusicVisualizer(isPlaying: true, color: model.nowPlaying.artworkColor, height: 11)
                        .onTapGesture { state.selectedTab = .home }
                }
                if settings.systemStatsEnabled, let temp = model.smc.cpuTemp {
                    HeaderTemp(temp: temp)
                        .onTapGesture { if settings.isTabEnabled(.system) { state.selectedTab = .system } }
                }
                if settings.showBatteryInHeader && model.battery.hasBattery {
                    HeaderBattery()
                }
                Button {
                    SettingsWindowController.show()
                    state.collapse()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(IslandIconButtonStyle(size: 24))
                .help("Settings")
            }
            .frame(width: sideWidth, alignment: .trailing)
        }
        .padding(.horizontal, inset)
    }

    private func tabButton(_ tab: ExpandedTab, selected: Bool) -> some View {
        Button {
            model.state.selectedTab = tab
        } label: {
            Image(systemName: tab.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? .white : .white.opacity(0.42))
                .frame(width: 24, height: 22)
                .background {
                    if selected {
                        Capsule()
                            .fill(.white.opacity(0.15))
                            .matchedGeometryEffect(id: "selectedTab", in: tabNamespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab.title)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

private struct HeaderTemp: View {
    let temp: Double

    private var tint: Color { temp >= 90 ? .red : (temp >= 75 ? .orange : .white.opacity(0.75)) }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "thermometer.medium")
                .font(.system(size: 11, weight: .semibold))
            Text("\(Int(temp.rounded()))°")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .foregroundStyle(tint)
        .animation(.smooth, value: temp)
        .help("SoC temperature")
    }
}

private struct HeaderBattery: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let battery = model.battery
        HStack(spacing: 5) {
            Text("\(battery.level)%")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.75))
            BatteryGlyph(level: battery.level, isCharging: battery.isCharging || battery.isPluggedIn, isLowPower: battery.isLowPowerMode)
        }
        .help(batteryHelp)
    }

    private var batteryHelp: String {
        let battery = model.battery
        guard let minutes = battery.minutesRemaining else { return battery.isPluggedIn ? "Plugged in" : "On battery" }
        let text = "\(minutes / 60)h \(minutes % 60)m"
        return battery.isCharging ? "\(text) until full" : "\(text) remaining"
    }
}

private struct HomeTabView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 16) {
            if model.settings.mediaEnabled {
                MediaPlayerView()
                    .frame(maxWidth: .infinity)
            }
            if model.settings.calendarEnabled {
                if model.settings.mediaEnabled {
                    Rectangle()
                        .fill(.white.opacity(0.08))
                        .frame(width: 1)
                        .padding(.vertical, 6)
                }
                CalendarPanel()
                    .frame(width: model.settings.mediaEnabled ? 196 : nil)
                    .frame(maxWidth: model.settings.mediaEnabled ? nil : .infinity)
            }
            if !model.settings.mediaEnabled && !model.settings.calendarEnabled {
                Text("Enable Media or Calendar in Settings")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Volume/brightness feedback shown in the notch row of an open island (expanded or mini player).
struct OverlayHUDRow: View {
    @Environment(AppModel.self) private var model
    let hud: HUDActivity
    let layout: IslandLayout

    var body: some View {
        let notch = model.state.notchSize
        let side = max(60, (layout.size.width - notch.width) / 2 - 8)
        let row = IslandLayout(size: layout.size, topRadius: layout.topRadius, bottomRadius: layout.bottomRadius, sideWidth: side)
        CompactRow(layout: row) {
            Group {
                if let variable = hud.symbolVariableValue {
                    Image(systemName: hud.symbol, variableValue: variable)
                } else {
                    Image(systemName: hud.symbol)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 6)
        } trailing: {
            HStack(spacing: 8) {
                ProgressCapsule(value: hud.isMuted ? 0 : hud.value, tint: hud.isMuted ? .white.opacity(0.35) : .white)
                    .frame(width: 70, height: 5)
                Text("\(hud.isMuted ? 0 : Int((hud.value * 100).rounded()))")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
        }
    }
}
