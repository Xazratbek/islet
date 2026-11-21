import SwiftUI

enum HUDKind: String, Equatable {
    case volume, brightness, keyboard
}

struct HUDActivity: Equatable {
    var kind: HUDKind
    var value: Double
    var isMuted = false

    var symbol: String {
        switch kind {
        case .volume:
            if isMuted || value <= 0.001 { return "speaker.slash.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return value < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboard:
            return value <= 0.001 ? "light.min" : "light.max"
        }
    }

    /// Variable-value for SF Symbols that support it (speaker waves fill progressively).
    var symbolVariableValue: Double? {
        kind == .volume && !isMuted ? value : nil
    }
}

enum BatteryEvent: Equatable {
    case charging(level: Int)
    case low(level: Int)
    case full
}

struct FocusEvent: Equatable {
    let isOn: Bool
    let name: String
    let symbol: String
    let tint: Color
}

/// Battery of a Bluetooth accessory; AirPods report buds and case separately.
struct DeviceBattery: Equatable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var single: Int?

    var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && single == nil }
}

struct BluetoothEvent: Equatable {
    let name: String
    let symbol: String
    let connected: Bool
    var battery: DeviceBattery?
}

struct MeetingAlert: Equatable {
    let id: String
    let title: String
    let start: Date
    let link: URL?
    let color: Color
}

struct IslandNotification: Identifiable, Equatable {
    enum Kind: Equatable { case message, call, missedCall }

    let id: Int64
    let bundleID: String
    let title: String
    let subtitle: String
    let body: String
    let date: Date
    let kind: Kind
}

/// An incoming call, detected from the messenger's call window (Accessibility) or its notification.
struct IncomingCall: Equatable {
    let id: String
    let bundleID: String
    let caller: String
    let detail: String
    let isVideo: Bool
    /// True when the app's own Accept/Decline buttons were found and can be pressed from the island.
    let canAnswer: Bool
}

struct ScreenshotItem: Equatable {
    let url: URL
    let date: Date
}

struct DownloadItem: Equatable {
    let url: URL
}

enum UnlockPhase: String, Equatable {
    /// Face glyph scanning (camera looks for a face when enabled).
    case scanning
    /// Glyph turns into a checkmark.
    case recognized
    /// The lock opens beside the notch.
    case unlocked
}

enum TransientActivity: Equatable {
    case hud(HUDActivity)
    case notification(IslandNotification)
    case call(IncomingCall)
    case battery(BatteryEvent)
    case focus(FocusEvent)
    case bluetooth(BluetoothEvent)
    case meeting(MeetingAlert)
    case timerDone
    case unlock(UnlockPhase)
    case screenshot(ScreenshotItem)
    case downloadDone(DownloadItem)

    var priority: Int {
        switch self {
        case .call: 100
        case .unlock: 90
        case .meeting: 70
        case .notification: 60
        case .timerDone: 55
        case .screenshot: 50
        case .downloadDone: 45
        case .hud: 40
        case .battery(.low): 35
        case .battery: 30
        case .bluetooth: 25
        case .focus: 20
        }
    }

    /// Activities in the same group replace each other in place instead of queueing.
    var group: String {
        switch self {
        case .hud: "hud"
        case .notification: "notification"
        case .call(let call): "call.\(call.id)"
        case .battery: "battery"
        case .focus: "focus"
        case .bluetooth: "bluetooth"
        case .meeting(let m): "meeting.\(m.id)"
        case .timerDone: "timer"
        case .unlock: "unlock"
        case .screenshot: "screenshot"
        case .downloadDone: "download"
        }
    }

    /// Identity used for content transitions; HUD value updates keep the same key so they don't re-animate.
    var contentKey: String {
        switch self {
        case .hud(let h): "hud.\(h.kind.rawValue)"
        case .notification(let n): "notification.\(n.id)"
        case .call(let call): "call.\(call.id)"
        case .battery(let e):
            switch e {
            case .charging: "battery.charging"
            case .low: "battery.low"
            case .full: "battery.full"
            }
        case .focus(let f): "focus.\(f.isOn)"
        case .bluetooth(let b): "bluetooth.\(b.name).\(b.connected)"
        case .meeting(let m): "meeting.\(m.id)"
        case .timerDone: "timerDone"
        // Scanning → recognized morphs inside one view; only the final lock-open swaps content.
        case .unlock(let phase): phase == .unlocked ? "unlock.open" : "unlock.scan"
        case .screenshot(let s): "screenshot.\(s.url.path)"
        case .downloadDone(let d): "download.\(d.url.path)"
        }
    }

    var isDroppable: Bool {
        if case .hud = self { return true }
        return false
    }

    var isSticky: Bool {
        if case .call = self { return true }
        return false
    }

    /// Important enough to interrupt an expanded island or the mini player (which comes back afterwards).
    var showsOverOpenIsland: Bool { priority >= 45 }

    var pausesOnHover: Bool {
        switch self {
        case .hud, .focus, .battery(.charging), .unlock: false
        default: true
        }
    }

    /// Hovering an interactive banner shouldn't expand the island.
    var blocksHoverExpand: Bool {
        switch self {
        case .notification, .call, .meeting, .timerDone, .unlock, .screenshot, .downloadDone: true
        default: false
        }
    }

    @MainActor
    func duration(_ settings: AppSettings) -> TimeInterval? {
        switch self {
        case .hud: 1.6
        case .notification: settings.notificationDuration
        case .call: 60
        case .battery(.charging): 3
        case .battery: 5
        case .focus: 2.5
        case .bluetooth(let event): event.battery == nil ? 3.5 : 5
        case .meeting: 12
        case .timerDone: 10
        case .unlock(let phase): phase == .unlocked ? 1.6 : 4
        case .screenshot: 8
        case .downloadDone: 6
        }
    }
}

enum CompactActivity: Equatable {
    case music, timer, download, call, recording, dictation
}

enum IslandPresentation: Equatable {
    case closed
    case compact(CompactActivity)
    /// Hover peek over the compact music activity: the mini player.
    case peek
    case transient(TransientActivity)
    case expanded
    /// Face ID-style enrollment ring, shown until finished or cancelled.
    case faceSetup

    var key: String {
        switch self {
        case .closed: "closed"
        case .compact(let c): "compact.\(c)"
        case .peek: "peek"
        case .transient(let t): "transient.\(t.contentKey)"
        case .expanded: "expanded"
        case .faceSetup: "faceSetup"
        }
    }
}

struct IslandLayout: Equatable {
    var size: CGSize
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var sideWidth: CGFloat = 0
    var showsShadow = true
    var isHidden = false
}
