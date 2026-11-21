import Foundation
import Observation

enum HUDStyle: String, CaseIterable, Identifiable {
    case island, minimal, classic

    var id: Self { self }

    var title: String {
        switch self {
        case .island: "Island"
        case .minimal: "Minimal"
        case .classic: "Classic"
        }
    }
}

enum IdleStyle: String, CaseIterable, Identifiable {
    case visible, hidden

    var id: Self { self }

    var title: String {
        switch self {
        case .visible: "Visible pill"
        case .hidden: "Blend with notch"
        }
    }
}

enum DisplayChoice: String, CaseIterable, Identifiable {
    case automatic, primary

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Built-in display (notch)"
        case .primary: "Primary display (menu bar)"
        }
    }
}

enum ExpandedTab: String, CaseIterable, Identifiable {
    case home, shelf, clipboard, notifications, todo, timer, system, mirror

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "Home"
        case .shelf: "Shelf"
        case .clipboard: "Clipboard"
        case .notifications: "Notifications"
        case .todo: "To-Do"
        case .timer: "Timer"
        case .system: "System"
        case .mirror: "Mirror"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .shelf: "tray.full.fill"
        case .clipboard: "doc.on.clipboard.fill"
        case .notifications: "bell.fill"
        case .todo: "checklist"
        case .timer: "timer"
        case .system: "fanblades.fill"
        case .mirror: "camera.fill"
        }
    }
}

enum HotkeyChoice: String, CaseIterable, Identifiable {
    case off, controlOptionI, optionCommandI, controlOptionSpace

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .controlOptionI: "\u{2303}\u{2325}I"
        case .optionCommandI: "\u{2325}\u{2318}I"
        case .controlOptionSpace: "\u{2303}\u{2325}Space"
        }
    }
}

/// The key held for push-to-talk dictation. A quick tap instead starts hands-free dictation.
enum DictationKey: String, CaseIterable, Identifiable {
    case off, rightOption, rightCommand, fn

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .rightOption: "Right \u{2325}"
        case .rightCommand: "Right \u{2318}"
        case .fn: "fn"
        }
    }
}

/// Script hint for Parakeet v3: it narrows the decoder to Latin or Cyrillic tokens, which stops
/// short phrases from coming out in the wrong alphabet. Auto lets the model pick.
enum VoiceLanguage: String, CaseIterable, Identifiable {
    case auto, english, russian

    var id: Self { self }

    var title: String {
        switch self {
        case .auto: "Automatic"
        case .english: "English"
        case .russian: "Russian"
        }
    }
}

/// Which microphone dictation records from. Bluetooth headsets drop to a low-quality call
/// profile and take 1–2 s to open their mic (the first words are lost), so the MacBook's own
/// microphone is the default.
enum VoiceMicrophone: String, CaseIterable, Identifiable {
    case builtIn, systemDefault

    var id: Self { self }

    var title: String {
        switch self {
        case .builtIn: "MacBook microphone"
        case .systemDefault: "System default"
        }
    }
}

enum AppDefaults {
    static let notificationApps = [
        "ru.keepcoder.Telegram",
        "org.telegram.desktop",
        "com.tdesktop.Telegram",
        "net.whatsapp.WhatsApp",
        "desktop.WhatsApp",
        "com.apple.MobileSMS",
        "com.apple.FaceTime",
        "com.apple.mobilephone",
    ]
}

@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    // General
    var openOnHover: Bool { didSet { save(openOnHover, "openOnHover") } }
    var hoverDelay: Double { didSet { save(hoverDelay, "hoverDelay") } }
    var closeOnMouseExit: Bool { didSet { save(closeOnMouseExit, "closeOnMouseExit") } }
    var hapticFeedback: Bool { didSet { save(hapticFeedback, "hapticFeedback") } }
    var displayChoice: DisplayChoice { didSet { save(displayChoice.rawValue, "displayChoice") } }
    var showOverFullscreen: Bool { didSet { save(showOverFullscreen, "showOverFullscreen") } }
    var showOnLockScreen: Bool { didSet { save(showOnLockScreen, "showOnLockScreen") } }
    var showMenuBarIcon: Bool { didSet { save(showMenuBarIcon, "showMenuBarIcon") } }

    // Appearance
    var expandedWidth: Double { didSet { save(expandedWidth, "expandedWidth") } }
    var enableShadow: Bool { didSet { save(enableShadow, "enableShadow") } }
    var tintFromArtwork: Bool { didSet { save(tintFromArtwork, "tintFromArtwork") } }
    var hoverBump: Bool { didSet { save(hoverBump, "hoverBump") } }
    var idleStyle: IdleStyle { didSet { save(idleStyle.rawValue, "idleStyle") } }

    // Media
    var mediaEnabled: Bool { didSet { save(mediaEnabled, "mediaEnabled") } }
    var showCompactMedia: Bool { didSet { save(showCompactMedia, "showCompactMedia") } }
    var showLyrics: Bool { didSet { save(showLyrics, "showLyrics") } }
    var realVisualizer: Bool { didSet { save(realVisualizer, "realVisualizer") } }
    var swipeGestures: Bool { didSet { save(swipeGestures, "swipeGestures") } }
    var scrollVolume: Bool { didSet { save(scrollVolume, "scrollVolume") } }
    var hotkey: HotkeyChoice { didSet { save(hotkey.rawValue, "hotkey") } }
    var showVisualizer: Bool { didSet { save(showVisualizer, "showVisualizer") } }
    var showCompactTitle: Bool { didSet { save(showCompactTitle, "showCompactTitle") } }
    var hoverMiniPlayer: Bool { didSet { save(hoverMiniPlayer, "hoverMiniPlayer") } }

    // HUD
    var hudEnabled: Bool { didSet { save(hudEnabled, "hudEnabled") } }
    var replaceSystemHUD: Bool { didSet { save(replaceSystemHUD, "replaceSystemHUD") } }
    var hudStyle: HUDStyle { didSet { save(hudStyle.rawValue, "hudStyle") } }
    var hideHUDDuringFocus: Bool { didSet { save(hideHUDDuringFocus, "hideHUDDuringFocus") } }

    // Battery
    var batteryAlerts: Bool { didSet { save(batteryAlerts, "batteryAlerts") } }
    var showChargingActivity: Bool { didSet { save(showChargingActivity, "showChargingActivity") } }
    var lowBatteryThreshold: Int { didSet { save(lowBatteryThreshold, "lowBatteryThreshold") } }
    var showBatteryInHeader: Bool { didSet { save(showBatteryInHeader, "showBatteryInHeader") } }

    // Notifications & calls
    var notificationsEnabled: Bool { didSet { save(notificationsEnabled, "notificationsEnabled") } }
    var notificationAllApps: Bool { didSet { save(notificationAllApps, "notificationAllApps") } }
    var notificationApps: [String] { didSet { save(notificationApps, "notificationApps") } }
    var notificationDuration: Double { didSet { save(notificationDuration, "notificationDuration") } }
    var respectFocus: Bool { didSet { save(respectFocus, "respectFocus") } }
    var hideWhenAppActive: Bool { didSet { save(hideWhenAppActive, "hideWhenAppActive") } }
    var detectCalls: Bool { didSet { save(detectCalls, "detectCalls") } }
    var showMessagePreview: Bool { didSet { save(showMessagePreview, "showMessagePreview") } }

    // Widgets
    var clipboardEnabled: Bool { didSet { save(clipboardEnabled, "clipboardEnabled") } }
    var clipboardLimit: Int { didSet { save(clipboardLimit, "clipboardLimit") } }
    var clipboardPasteOnSelect: Bool { didSet { save(clipboardPasteOnSelect, "clipboardPasteOnSelect") } }
    var shelfEnabled: Bool { didSet { save(shelfEnabled, "shelfEnabled") } }
    var shelfRemoveAfterDrag: Bool { didSet { save(shelfRemoveAfterDrag, "shelfRemoveAfterDrag") } }
    var calendarEnabled: Bool { didSet { save(calendarEnabled, "calendarEnabled") } }
    var meetingAlerts: Bool { didSet { save(meetingAlerts, "meetingAlerts") } }
    var meetingAlertMinutes: Int { didSet { save(meetingAlertMinutes, "meetingAlertMinutes") } }
    var focusAlerts: Bool { didSet { save(focusAlerts, "focusAlerts") } }
    var bluetoothAlerts: Bool { didSet { save(bluetoothAlerts, "bluetoothAlerts") } }
    var timerEnabled: Bool { didSet { save(timerEnabled, "timerEnabled") } }
    var mirrorEnabled: Bool { didSet { save(mirrorEnabled, "mirrorEnabled") } }
    var todoEnabled: Bool { didSet { save(todoEnabled, "todoEnabled") } }
    var screenshotPreview: Bool { didSet { save(screenshotPreview, "screenshotPreview") } }
    var downloadProgress: Bool { didSet { save(downloadProgress, "downloadProgress") } }
    var screenRecordingIndicator: Bool { didSet { save(screenRecordingIndicator, "screenRecordingIndicator") } }
    var systemStatsEnabled: Bool { didSet { save(systemStatsEnabled, "systemStatsEnabled") } }
    var airpodsBattery: Bool { didSet { save(airpodsBattery, "airpodsBattery") } }
    var weatherEnabled: Bool { didSet { save(weatherEnabled, "weatherEnabled") } }
    var weatherCity: String { didSet { save(weatherCity, "weatherCity") } }
    var weatherFahrenheit: Bool { didSet { save(weatherFahrenheit, "weatherFahrenheit") } }

    // Calls & lock screen
    var callWindowDetection: Bool { didSet { save(callWindowDetection, "callWindowDetection") } }
    var unlockAnimation: Bool { didSet { save(unlockAnimation, "unlockAnimation") } }
    var faceScanCamera: Bool { didSet { save(faceScanCamera, "faceScanCamera") } }
    var faceScanEnrolled: Bool { didSet { save(faceScanEnrolled, "faceScanEnrolled") } }

    // Voice (Parakeet speech-to-text)
    var dictationEnabled: Bool { didSet { save(dictationEnabled, "dictationEnabled") } }
    var dictationKey: DictationKey { didSet { save(dictationKey.rawValue, "dictationKey") } }
    var dictationRestoreClipboard: Bool { didSet { save(dictationRestoreClipboard, "dictationRestoreClipboard") } }
    var voiceLanguage: VoiceLanguage { didSet { save(voiceLanguage.rawValue, "voiceLanguage") } }
    var voiceMicrophone: VoiceMicrophone { didSet { save(voiceMicrophone.rawValue, "voiceMicrophone") } }
    var voiceReminders: Bool { didSet { save(voiceReminders, "voiceReminders") } }
    var callCaptions: Bool { didSet { save(callCaptions, "callCaptions") } }
    var callCaptionsIncludeMe: Bool { didSet { save(callCaptionsIncludeMe, "callCaptionsIncludeMe") } }
    var saveCallTranscripts: Bool { didSet { save(saveCallTranscripts, "saveCallTranscripts") } }

    /// Any feature that needs the Parakeet model loaded.
    var anyVoiceFeature: Bool { dictationEnabled || callCaptions || voiceReminders }

    private init() {
        openOnHover = Self.load("openOnHover", true)
        hoverDelay = Self.load("hoverDelay", 0.12)
        closeOnMouseExit = Self.load("closeOnMouseExit", true)
        hapticFeedback = Self.load("hapticFeedback", true)
        displayChoice = DisplayChoice(rawValue: Self.load("displayChoice", "automatic")) ?? .automatic
        showOverFullscreen = Self.load("showOverFullscreen", true)
        showOnLockScreen = Self.load("showOnLockScreen", true)
        showMenuBarIcon = Self.load("showMenuBarIcon", true)

        expandedWidth = Self.load("expandedWidth", 620.0)
        enableShadow = Self.load("enableShadow", true)
        tintFromArtwork = Self.load("tintFromArtwork", true)
        hoverBump = Self.load("hoverBump", true)
        idleStyle = IdleStyle(rawValue: Self.load("idleStyle", "visible")) ?? .visible

        mediaEnabled = Self.load("mediaEnabled", true)
        showCompactMedia = Self.load("showCompactMedia", true)
        showLyrics = Self.load("showLyrics", true)
        realVisualizer = Self.load("realVisualizer", true)
        swipeGestures = Self.load("swipeGestures", true)
        scrollVolume = Self.load("scrollVolume", true)
        hotkey = HotkeyChoice(rawValue: Self.load("hotkey", "controlOptionI")) ?? .controlOptionI
        showVisualizer = Self.load("showVisualizer", true)
        showCompactTitle = Self.load("showCompactTitle", false)
        hoverMiniPlayer = Self.load("hoverMiniPlayer", false)

        hudEnabled = Self.load("hudEnabled", true)
        replaceSystemHUD = Self.load("replaceSystemHUD", true)
        hudStyle = HUDStyle(rawValue: Self.load("hudStyle", "island")) ?? .island
        hideHUDDuringFocus = Self.load("hideHUDDuringFocus", false)

        batteryAlerts = Self.load("batteryAlerts", true)
        showChargingActivity = Self.load("showChargingActivity", true)
        lowBatteryThreshold = Self.load("lowBatteryThreshold", 20)
        showBatteryInHeader = Self.load("showBatteryInHeader", true)

        notificationsEnabled = Self.load("notificationsEnabled", true)
        notificationAllApps = Self.load("notificationAllApps", false)
        notificationApps = Self.load("notificationApps", AppDefaults.notificationApps)
        notificationDuration = Self.load("notificationDuration", 5.0)
        respectFocus = Self.load("respectFocus", true)
        hideWhenAppActive = Self.load("hideWhenAppActive", true)
        detectCalls = Self.load("detectCalls", true)
        showMessagePreview = Self.load("showMessagePreview", true)

        clipboardEnabled = Self.load("clipboardEnabled", true)
        clipboardLimit = Self.load("clipboardLimit", 40)
        clipboardPasteOnSelect = Self.load("clipboardPasteOnSelect", false)
        shelfEnabled = Self.load("shelfEnabled", true)
        shelfRemoveAfterDrag = Self.load("shelfRemoveAfterDrag", false)
        calendarEnabled = Self.load("calendarEnabled", true)
        meetingAlerts = Self.load("meetingAlerts", true)
        meetingAlertMinutes = Self.load("meetingAlertMinutes", 5)
        focusAlerts = Self.load("focusAlerts", true)
        bluetoothAlerts = Self.load("bluetoothAlerts", true)
        timerEnabled = Self.load("timerEnabled", true)
        mirrorEnabled = Self.load("mirrorEnabled", true)
        todoEnabled = Self.load("todoEnabled", true)
        screenshotPreview = Self.load("screenshotPreview", true)
        downloadProgress = Self.load("downloadProgress", true)
        screenRecordingIndicator = Self.load("screenRecordingIndicator", false)
        systemStatsEnabled = Self.load("systemStatsEnabled", true)
        airpodsBattery = Self.load("airpodsBattery", true)
        weatherEnabled = Self.load("weatherEnabled", true)
        weatherCity = Self.load("weatherCity", "")
        weatherFahrenheit = Self.load("weatherFahrenheit", false)

        callWindowDetection = Self.load("callWindowDetection", true)
        unlockAnimation = Self.load("unlockAnimation", true)
        faceScanCamera = Self.load("faceScanCamera", true)
        faceScanEnrolled = Self.load("faceScanEnrolled", false)

        dictationEnabled = Self.load("dictationEnabled", true)
        dictationKey = DictationKey(rawValue: Self.load("dictationKey", "rightOption")) ?? .rightOption
        dictationRestoreClipboard = Self.load("dictationRestoreClipboard", true)
        voiceLanguage = VoiceLanguage(rawValue: Self.load("voiceLanguage", "auto")) ?? .auto
        voiceMicrophone = VoiceMicrophone(rawValue: Self.load("voiceMicrophone", "builtIn")) ?? .builtIn
        voiceReminders = Self.load("voiceReminders", true)
        callCaptions = Self.load("callCaptions", true)
        callCaptionsIncludeMe = Self.load("callCaptionsIncludeMe", false)
        saveCallTranscripts = Self.load("saveCallTranscripts", false)
    }

    func isTabEnabled(_ tab: ExpandedTab) -> Bool {
        switch tab {
        case .home: true
        case .shelf: shelfEnabled
        case .clipboard: clipboardEnabled
        case .notifications: notificationsEnabled
        case .timer: timerEnabled
        case .system: systemStatsEnabled
        case .mirror: mirrorEnabled
        case .todo: todoEnabled
        }
    }

    private func save(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    private static func load<T>(_ key: String, _ fallback: T) -> T {
        UserDefaults.standard.object(forKey: key) as? T ?? fallback
    }
}
