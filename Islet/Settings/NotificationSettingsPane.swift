import SwiftUI
import UniformTypeIdentifiers

struct NotificationSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                DescribedToggle(
                    title: "Show notifications in the island",
                    description: "Messages and calls slide out of the notch with the sender and a preview.",
                    isOn: $settings.notificationsEnabled
                )
                LabeledContent("Full Disk Access") {
                    if model.notifications.isAuthorized {
                        StatusBadge(isOK: true, okText: "Connected")
                    } else {
                        HStack {
                            StatusBadge(isOK: false)
                            Button("Open Settings") { Permissions.open(.fullDiskAccess) }
                        }
                    }
                }
            } footer: {
                Text("macOS has no public API for other apps' notifications, so Islet reads the system notification database. A future macOS update may break this until the app is updated.")
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("To avoid seeing the banner twice (macOS and the island), set each messenger's alert style to **None** — the banner stops popping up but the notification still reaches the island.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("System Settings → Notifications → Telegram / WhatsApp → Alert style: None. Keep “Allow Notifications” on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open Notification Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                }
                .padding(.vertical, 2)
            } header: {
                Text("Hide the macOS banner")
            }

            Section("Apps") {
                Toggle("All apps", isOn: $settings.notificationAllApps)
                    .toggleStyle(.switch)
                if !settings.notificationAllApps {
                    ForEach(settings.notificationApps, id: \.self) { bundleID in
                        AppRow(bundleID: bundleID) {
                            settings.notificationApps.removeAll { $0 == bundleID }
                        }
                    }
                    Button("Add App…", action: addApps)
                }
            }

            Section("Behavior") {
                LabeledContent("Show for") {
                    HStack(spacing: 12) {
                        Slider(value: $settings.notificationDuration, in: 3...12, step: 1)
                            .frame(width: 180)
                        Text("\(Int(settings.notificationDuration)) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                Toggle("Show message preview", isOn: $settings.showMessagePreview)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Skip when the app is in front", description: "No banner for Telegram while you're already in Telegram.", isOn: $settings.hideWhenAppActive)
                DescribedToggle(title: "Respect Focus", description: "Silence message banners while a Focus is on. Calls still come through.", isOn: $settings.respectFocus)
                DescribedToggle(title: "Detect calls", description: "Incoming WhatsApp, Telegram and FaceTime calls get a call card in the island.", isOn: $settings.detectCalls)
                DescribedToggle(title: "Answer from the island", description: "Finds the Accept / Decline buttons in the messenger's call window so the island can press them. Needs Accessibility.", isOn: $settings.callWindowDetection)
                    .disabled(!settings.detectCalls)
            }
            .disabled(!settings.notificationsEnabled)
        }
        .settingsPaneStyle()
    }

    private func addApps() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let bundleID = Bundle(url: url)?.bundleIdentifier,
                  !settings.notificationApps.contains(bundleID) else { continue }
            settings.notificationApps.append(bundleID)
        }
    }
}

private struct AppRow: View {
    let bundleID: String
    let onRemove: () -> Void

    var body: some View {
        let installed = AppInfo.url(for: bundleID) != nil
        HStack(spacing: 10) {
            AppIconView(bundleID: bundleID, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(AppInfo.name(for: bundleID))
                Text(installed ? bundleID : "\(bundleID) · not installed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive, action: onRemove) {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .opacity(installed ? 1 : 0.55)
    }
}
