import SwiftUI

struct NotificationListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let notifications = model.notifications
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recent", systemImage: "bell")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                if !notifications.recent.isEmpty {
                    Button("Clear") { notifications.clearRecent() }
                        .buttonStyle(IslandPillButtonStyle())
                }
            }

            if !notifications.isAuthorized {
                VStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("Grant Full Disk Access to mirror Telegram, WhatsApp and other notifications.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                    Button("Open Privacy Settings") { Permissions.open(.fullDiskAccess) }
                        .buttonStyle(IslandPillButtonStyle(tint: .blue))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if notifications.recent.isEmpty {
                Text("No notifications yet")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 4) {
                        ForEach(notifications.recent) { notification in
                            NotificationRow(notification: notification)
                        }
                    }
                }
                .scrollIndicators(.never)
            }
        }
    }
}

private struct NotificationRow: View {
    @Environment(AppModel.self) private var model
    let notification: IslandNotification
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(bundleID: notification.bundleID, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if notification.kind != .message {
                        Image(systemName: notification.kind == .call ? "phone.fill" : "phone.down.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(notification.kind == .call ? .green : .red)
                    }
                    Text(notification.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Text(model.settings.showMessagePreview ? notification.body : AppInfo.name(for: notification.bundleID))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(shortRelativeTime(notification.date))
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(isHovering ? 0.09 : 0.04)))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture {
            AppInfo.open(bundleID: notification.bundleID)
            model.state.collapse()
        }
    }
}
