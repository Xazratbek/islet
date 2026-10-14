import SwiftUI

struct TransientActivityView: View {
    @Environment(AppModel.self) private var model
    let activity: TransientActivity
    let layout: IslandLayout

    var body: some View {
        switch activity {
        case .hud(let hud):
            HUDView(hud: hud, layout: layout)
        case .battery(.charging(let level)):
            ChargingView(level: level, layout: layout)
        case .battery(.low(let level)):
            BannerContainer(layout: layout) {
                MiniBanner(symbol: "battery.25percent", tint: .red, title: "Low Battery", subtitle: "\(level)% remaining")
            }
        case .battery(.full):
            BannerContainer(layout: layout) {
                MiniBanner(symbol: "battery.100percent.bolt", tint: .green, title: "Fully Charged", subtitle: "You can unplug your Mac")
            }
        case .focus(let focus):
            FocusView(focus: focus, layout: layout)
        case .bluetooth(let device) where device.connected && device.battery != nil:
            BannerContainer(layout: layout) { BluetoothBatteryBanner(device: device) }
        case .bluetooth(let device):
            BannerContainer(layout: layout) {
                MiniBanner(
                    symbol: device.symbol,
                    tint: device.connected ? .blue : .gray,
                    title: device.name,
                    subtitle: device.connected ? "Connected" : "Disconnected"
                )
            }
        case .meeting(let meeting):
            BannerContainer(layout: layout) { MeetingBanner(meeting: meeting) }
        case .timerDone:
            BannerContainer(layout: layout) {
                MiniBanner(symbol: "timer", tint: .orange, title: "Timer Done", subtitle: "Time's up!") {
                    HStack(spacing: 6) {
                        Button("+1 min") {
                            model.timer.start(minutes: 1)
                            model.state.dismissCurrent()
                        }
                        .buttonStyle(IslandPillButtonStyle())
                        Button("Stop") { model.state.dismissCurrent() }
                            .buttonStyle(IslandPillButtonStyle(tint: .orange))
                    }
                }
            }
        case .notification(let notification):
            BannerContainer(layout: layout) { NotificationBanner(notification: notification) }
        case .call(let call):
            BannerContainer(layout: layout) { CallBanner(call: call) }
        case .unlock(.unlocked):
            if FaceUnlockSettings.shared.originalStyle {
                GlanceUnlockView(media: .success, layout: layout)
            } else {
                UnlockOpenView(layout: layout)
            }
        case .unlock(let phase):
            if FaceUnlockSettings.shared.originalStyle {
                GlanceUnlockView(media: phase == .recognized ? .success : .idle, layout: layout)
            } else {
                UnlockScanView(phase: phase, layout: layout)
            }
        case .screenshot(let item):
            BannerContainer(layout: layout) { ScreenshotBanner(item: item) }
        case .downloadDone(let item):
            BannerContainer(layout: layout) { DownloadDoneBanner(item: item) }
        }
    }
}

// MARK: - HUD

private struct HUDView: View {
    @Environment(AppModel.self) private var model
    let hud: HUDActivity
    let layout: IslandLayout

    private var percent: Int { Int((hud.value * 100).rounded()) }

    private var tint: Color {
        hud.isMuted ? .white.opacity(0.35) : .white
    }

    var body: some View {
        switch model.settings.hudStyle {
        case .island:
            CompactRow(layout: layout) {
                icon(size: 13)
            } trailing: {
                HStack(spacing: 7) {
                    ProgressCapsule(value: hud.isMuted ? 0 : hud.value, tint: tint)
                        .frame(width: 56, height: 5)
                    Text("\(hud.isMuted ? 0 : percent)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 24, alignment: .trailing)
                        .contentTransition(.numericText())
                }
            }
        case .minimal:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                ProgressCapsule(value: hud.isMuted ? 0 : hud.value, tint: tint)
                    .frame(height: 4)
                    .padding(.horizontal, layout.topRadius + 14)
                    .padding(.bottom, 4)
            }
        case .classic:
            BannerContainer(layout: layout) {
                HStack(spacing: 12) {
                    icon(size: 15).frame(width: 22)
                    ProgressCapsule(value: hud.isMuted ? 0 : hud.value, tint: tint)
                        .frame(height: 6)
                    Text("\(hud.isMuted ? 0 : percent)%")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 38, alignment: .trailing)
                        .contentTransition(.numericText())
                }
            }
        }
    }

    @ViewBuilder
    private func icon(size: CGFloat) -> some View {
        Group {
            if let variable = hud.symbolVariableValue {
                Image(systemName: hud.symbol, variableValue: variable)
            } else {
                Image(systemName: hud.symbol)
            }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(.white)
        .contentTransition(.symbolEffect(.replace))
    }
}

// MARK: - Battery & Focus

private struct ChargingView: View {
    @Environment(AppModel.self) private var model
    let level: Int
    let layout: IslandLayout

    var body: some View {
        CompactRow(layout: layout) {
            HStack(spacing: 4) {
                Image(systemName: "bolt.fill")
                    .symbolEffect(.pulse, options: .repeating)
                Text("Charging")
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.green)
        } trailing: {
            HStack(spacing: 6) {
                Text("\(level)%")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.green)
                BatteryGlyph(level: level, isCharging: true)
            }
        }
    }
}

private struct FocusView: View {
    let focus: FocusEvent
    let layout: IslandLayout

    var body: some View {
        CompactRow(layout: layout) {
            HStack(spacing: 5) {
                Image(systemName: focus.symbol)
                    .foregroundStyle(focus.isOn ? focus.tint : .white.opacity(0.5))
                    .symbolEffect(.bounce, value: focus.isOn)
                Text(focus.name)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))
        } trailing: {
            Text(focus.isOn ? "On" : "Off")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(focus.isOn ? focus.tint : .white.opacity(0.5))
        }
    }
}

// MARK: - Banners

struct MiniBanner<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.2))
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, value: title)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            accessory
        }
    }
}

extension MiniBanner where Accessory == EmptyView {
    init(symbol: String, tint: Color, title: String, subtitle: String) {
        self.init(symbol: symbol, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}

private struct MeetingBanner: View {
    @Environment(AppModel.self) private var model
    let meeting: MeetingAlert

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let minutes = max(0, Int(ceil(meeting.start.timeIntervalSince(context.date) / 60)))
            MiniBanner(
                symbol: "calendar",
                tint: meeting.color,
                title: meeting.title,
                subtitle: minutes == 0 ? "Starting now" : "Starts in \(minutes) min"
            ) {
                if let link = meeting.link {
                    Button {
                        NSWorkspace.shared.open(link)
                        model.state.dismissCurrent()
                    } label: {
                        Label("Join", systemImage: "video.fill")
                    }
                    .buttonStyle(IslandPillButtonStyle(tint: .green))
                }
            }
        }
    }
}

private struct NotificationBanner: View {
    @Environment(AppModel.self) private var model
    let notification: IslandNotification

    private var bodyText: String {
        model.settings.showMessagePreview ? notification.body : "New message"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AppIconView(bundleID: notification.bundleID, size: 40)
                .overlay(alignment: .bottomTrailing) {
                    if notification.kind == .missedCall {
                        Image(systemName: "phone.down.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white, .red)
                            .offset(x: 3, y: 3)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(notification.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(AppInfo.name(for: notification.bundleID))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
                if !notification.subtitle.isEmpty {
                    Text(notification.subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                Text(bodyText)
                    .font(.system(size: 12))
                    .foregroundStyle(notification.kind == .missedCall ? .red.opacity(0.9) : .white.opacity(0.72))
                    .lineLimit(notification.subtitle.isEmpty ? 2 : 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            AppInfo.open(bundleID: notification.bundleID)
            model.state.dismissCurrent()
        }
    }
}

private struct CallBanner: View {
    @Environment(AppModel.self) private var model
    let call: IncomingCall

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                PulsingRings(color: .green)
                AppIconView(bundleID: call.bundleID, size: 44)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text(call.caller)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: call.isVideo ? "video.fill" : "phone.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("\(AppInfo.name(for: call.bundleID)) · \(call.detail)")
                        .lineLimit(1)
                }
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
            }

            Spacer(minLength: 8)

            CircleActionButton(symbol: "phone.down.fill", color: .red) {
                if call.canAnswer {
                    model.calls.decline(call)
                } else {
                    // Notification-only call (Meet/FaceTime): press the macOS banner's own Decline.
                    SystemNotificationCall.press(accept: false)
                }
                model.state.dismissCurrent()
            }
            .help("Decline")
            CircleActionButton(symbol: call.isVideo ? "video.fill" : "phone.fill", color: .green) {
                if call.canAnswer {
                    model.calls.answer(call)
                } else if !SystemNotificationCall.press(accept: true) {
                    // Couldn't reach the banner's button — at least bring the app forward.
                    AppInfo.open(bundleID: call.bundleID)
                }
                model.state.dismissCurrent()
            }
            .symbolEffect(.wiggle, options: .repeating)
            .help("Accept")
        }
    }
}

// MARK: - Bluetooth battery

private struct BluetoothBatteryBanner: View {
    let device: BluetoothEvent

    var body: some View {
        let battery = device.battery ?? DeviceBattery()
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.white.opacity(0.1))
                Image(systemName: device.symbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white)
                    .symbolEffect(.bounce, value: device.name)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("Connected")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
            }
            Spacer(minLength: 8)
            HStack(spacing: 12) {
                if let left = battery.left { BatteryRing(level: left, label: "L") }
                if let right = battery.right { BatteryRing(level: right, label: "R") }
                if let caseLevel = battery.caseLevel { BatteryRing(level: caseLevel, label: "Case") }
                if battery.left == nil && battery.right == nil, let single = battery.single {
                    BatteryRing(level: single, label: "")
                }
            }
        }
    }
}

/// iPhone battery-widget style ring with the percentage inside.
struct BatteryRing: View {
    let level: Int
    let label: String
    @State private var shown = 0.0

    private var tint: Color { level <= 20 ? .red : (level <= 35 ? .yellow : .green) }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(tint.opacity(0.22), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: shown)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(level)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.8, dampingFraction: 0.85).delay(0.15)) { shown = Double(level) / 100 }
        }
    }
}

// MARK: - Screenshot & download

private struct ScreenshotBanner: View {
    @Environment(AppModel.self) private var model
    let item: ScreenshotItem
    @State private var image: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle().fill(.white.opacity(0.08))
                }
            }
            .frame(width: 116, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.15), lineWidth: 0.5))
            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
            .onTapGesture {
                NSWorkspace.shared.open(item.url)
                model.state.dismissCurrent()
            }
            .help("Drag to share, click to open")

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Screenshot")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Drag it anywhere, or:")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                }
                HStack(spacing: 4) {
                    action("doc.on.doc", help: "Copy") {
                        NSPasteboard.general.clearContents()
                        if let image = NSImage(contentsOf: item.url) { NSPasteboard.general.writeObjects([image]) }
                    }
                    action("dot.radiowaves.left.and.right", help: "AirDrop") { model.shelf.airDrop([item.url]) }
                    action("tray.and.arrow.down", help: "Add to Shelf") {
                        model.shelf.add(urls: [item.url])
                        model.state.expand(tab: .shelf)
                    }
                    action("folder", help: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                    }
                    action("trash", help: "Delete") {
                        try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .task(id: item.url) {
            let url = item.url
            image = await Task.detached { NSImage(contentsOf: url) }.value
        }
    }

    private func action(_ symbol: String, help: String, perform: @escaping () -> Void) -> some View {
        Button {
            perform()
            model.state.dismissCurrent()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .buttonStyle(IslandIconButtonStyle(size: 30, cornerRadius: 9))
        .help(help)
    }
}

private struct DownloadDoneBanner: View {
    @Environment(AppModel.self) private var model
    let item: DownloadItem

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
                .resizable()
                .frame(width: 38, height: 38)
                .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Downloaded")
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 8)
            Button("Open") {
                NSWorkspace.shared.open(item.url)
                model.state.dismissCurrent()
            }
            .buttonStyle(IslandPillButtonStyle(tint: .blue))
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                model.state.dismissCurrent()
            } label: {
                Image(systemName: "folder.fill")
            }
            .buttonStyle(IslandPillButtonStyle())
            .help("Show in Finder")
        }
    }
}
