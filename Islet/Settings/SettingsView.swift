import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, media, hud, notifications, voice, faceID, battery, widgets, permissions, about

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .media: "Media"
        case .hud: "HUD"
        case .notifications: "Notifications"
        case .voice: "Voice"
        case .faceID: "Face ID & Lock"
        case .battery: "Battery"
        case .widgets: "Widgets"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .media: "music.note"
        case .hud: "speaker.wave.2"
        case .notifications: "bell.badge"
        case .voice: "waveform"
        case .faceID: "faceid"
        case .battery: "battery.75percent"
        case .widgets: "square.grid.2x2"
        case .permissions: "lock.shield"
        case .about: "info.circle"
        }
    }
}

@MainActor
@Observable
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var selectedTab: SettingsTab? = .general
    private init() {}
}

enum AppVersion {
    static let displayString: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "Version \(version) (\(build))"
    }()
}

struct SettingsView: View {
    @State private var navigation = SettingsNavigation.shared
    @State private var history: [SettingsTab] = [.general]
    @State private var historyIndex = 0
    @State private var isHistoryNavigation = false

    private var activeTab: SettingsTab { navigation.selectedTab ?? .general }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: $navigation.selectedTab) {
                ForEach(SettingsTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.systemImage)
                        .foregroundStyle(.primary)
                        .tag(tab)
                }
                Text(AppVersion.displayString)
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .fontDesign(.monospaced)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
            }
            .listStyle(.sidebar)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .navigationTitle("Settings")
            .navigationSplitViewColumnWidth(min: 210, ideal: 210, max: 210)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(activeTab)
                .navigationTitle(activeTab.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .navigationTitle("Settings")
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 680, minHeight: 500)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { go(by: -1) } label: { Image(systemName: "chevron.left") }
                    .disabled(historyIndex == 0)
                Button { go(by: 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(historyIndex >= history.count - 1)
            }
        }
        .onChange(of: navigation.selectedTab) { _, newValue in
            record(newValue)
        }
    }

    @ViewBuilder
    private func detail(_ tab: SettingsTab) -> some View {
        switch tab {
        case .general: GeneralSettingsPane()
        case .appearance: AppearanceSettingsPane()
        case .media: MediaSettingsPane()
        case .hud: HUDSettingsPane()
        case .notifications: NotificationSettingsPane()
        case .voice: VoiceSettingsPane()
        case .faceID: FaceIDSettingsPane()
        case .battery: BatterySettingsPane()
        case .widgets: WidgetSettingsPane()
        case .permissions: PermissionsSettingsPane()
        case .about: AboutSettingsPane()
        }
    }

    private func go(by delta: Int) {
        let target = historyIndex + delta
        guard history.indices.contains(target) else { return }
        isHistoryNavigation = true
        historyIndex = target
        navigation.selectedTab = history[target]
        DispatchQueue.main.async { isHistoryNavigation = false }
    }

    private func record(_ tab: SettingsTab?) {
        guard !isHistoryNavigation, let tab, history.last != tab else { return }
        if historyIndex < history.count - 1 {
            history = Array(history.prefix(historyIndex + 1))
        }
        history.append(tab)
        historyIndex = history.count - 1
    }
}

// MARK: - Shared pane helpers

extension View {
    func settingsPaneStyle() -> some View {
        formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .contentMargins(.top, 8, for: .scrollContent)
    }
}

struct DescribedToggle: View {
    let title: String
    let description: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }
}

struct StatusBadge: View {
    let isOK: Bool
    var okText = "Granted"
    var badText = "Not granted"

    var body: some View {
        Label(isOK ? okText : badText, systemImage: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(isOK ? .green : .orange)
    }
}
