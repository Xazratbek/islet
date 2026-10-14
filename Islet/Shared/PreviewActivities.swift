import SwiftUI

/// Sample activities for the Settings "Try it" section (and DEBUG-build CLI triggers).
@MainActor
enum PreviewActivity: String, CaseIterable, Identifiable {
    case message, call, missedCall, volume, brightness, charging, lowBattery, focus, airpods, meeting, timerDone, unlock, screenshot, download

    var id: Self { self }

    var title: String {
        switch self {
        case .message: "Telegram message"
        case .call: "WhatsApp call"
        case .missedCall: "Missed call"
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .charging: "Charging"
        case .lowBattery: "Low battery"
        case .focus: "Focus on"
        case .airpods: "AirPods"
        case .meeting: "Meeting"
        case .timerDone: "Timer done"
        case .unlock: "Unlock"
        case .screenshot: "Screenshot"
        case .download: "Download"
        }
    }

    func play(on model: AppModel) {
        let state = model.state
        switch self {
        case .message:
            state.present(.notification(IslandNotification(
                id: -1, bundleID: "ru.keepcoder.Telegram", title: "Aziz", subtitle: "",
                body: "Salom! Bugun kechqurun uchrashamizmi? 🙂", date: Date(), kind: .message
            )))
        case .call:
            state.present(.call(IncomingCall(
                id: "preview", bundleID: "net.whatsapp.WhatsApp", caller: "Onam",
                detail: "Incoming voice call", isVideo: false, canAnswer: false
            )))
        case .missedCall:
            state.present(.notification(IslandNotification(
                id: -3, bundleID: "net.whatsapp.WhatsApp", title: "Akam", subtitle: "",
                body: "Missed voice call", date: Date(), kind: .missedCall
            )))
        case .volume:
            state.present(.hud(HUDActivity(kind: .volume, value: Double(model.audio.volume), isMuted: model.audio.isMuted)))
        case .brightness:
            state.present(.hud(HUDActivity(kind: .brightness, value: 0.7)))
        case .charging:
            state.present(.battery(.charging(level: model.battery.level)))
        case .lowBattery:
            state.present(.battery(.low(level: 15)))
        case .focus:
            state.present(.focus(FocusEvent(isOn: true, name: "Do Not Disturb", symbol: "moon.fill", tint: .indigo)))
        case .airpods:
            state.present(.bluetooth(BluetoothEvent(
                name: "AirPods Pro", symbol: SymbolPicker.first("airpods.pro", "airpodspro", "airpods"), connected: true,
                battery: DeviceBattery(left: 92, right: 88, caseLevel: 64)
            )))
        case .meeting:
            state.present(.meeting(MeetingAlert(
                id: UUID().uuidString, title: "Daily standup", start: Date().addingTimeInterval(300),
                link: URL(string: "https://meet.google.com"), color: .blue
            )))
        case .timerDone:
            state.present(.timerDone)
        case .unlock:
            model.previewUnlock()
        case .screenshot:
            if let url = Self.latestScreenshot() {
                state.present(.screenshot(ScreenshotItem(url: url, date: Date())))
            }
        case .download:
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let newest = (try? FileManager.default.contentsOfDirectory(at: downloads, includingPropertiesForKeys: [.contentModificationDateKey]))?
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .max { ($0.modificationDate ?? .distantPast) < ($1.modificationDate ?? .distantPast) }
            state.present(.downloadDone(DownloadItem(url: newest ?? downloads)))
        }
    }

    /// Most recent screenshot on the Desktop (or the custom screenshot folder).
    private static func latestScreenshot() -> URL? {
        let custom = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let folder = custom.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            ?? FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { ["png", "jpg", "heic"].contains($0.pathExtension.lowercased()) }
            .max { ($0.modificationDate ?? .distantPast) < ($1.modificationDate ?? .distantPast) }
    }
}

private extension URL {
    var modificationDate: Date? {
        (try? resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

#if DEBUG
/// `osascript -l JavaScript` can post `uz.xazratbek.Islet.debug` with an object such as
/// "call", "expand:shelf" or "collapse" to drive the island without clicking.
@MainActor
enum DebugHooks {
    static func install(model: AppModel) {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("uz.xazratbek.Islet.debug"), object: nil, queue: .main
        ) { notification in
            let command = notification.object as? String ?? ""
            MainActor.assumeIsolated {
                if let preview = PreviewActivity(rawValue: command) {
                    preview.play(on: model)
                } else if command.hasPrefix("expand") {
                    let tab = ExpandedTab(rawValue: String(command.dropFirst("expand:".count)))
                    model.state.expand(tab: tab)
                } else if command == "sampleMusic" {
                    model.nowPlaying.debugShowSample()
                } else if command == "peek" {
                    model.state.peek()
                } else if command == "faceSetup" {
                    model.startFaceSetup()
                } else if command == "axdump" {
                    model.calls.dumpWindows(to: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("islet-ax.txt"))
                } else if command == "collapse" {
                    model.state.collapse()
                } else if command == "dismiss" {
                    model.state.dismissCurrent()
                } else if command.hasPrefix("timer:") {
                    model.timer.start(minutes: Double(command.dropFirst("timer:".count)) ?? 1)
                } else if command.hasPrefix("settings") {
                    SettingsWindowController.show(tab: SettingsTab(rawValue: String(command.dropFirst("settings:".count))))
                }
            }
        }
    }
}
#endif
