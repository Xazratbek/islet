import AppKit
import ApplicationServices
import AVFoundation
import EventKit

@MainActor
enum Permissions {
    enum Pane: String {
        case accessibility = "Privacy_Accessibility"
        case fullDiskAccess = "Privacy_AllFiles"
        case calendars = "Privacy_Calendars"
        case camera = "Privacy_Camera"
        case bluetooth = "Privacy_Bluetooth"
        case screenRecording = "Privacy_ScreenCapture"
        case location = "Privacy_LocationServices"
        case reminders = "Privacy_Reminders"
        case microphone = "Privacy_Microphone"
    }

    static var hasAccessibility: Bool { AXIsProcessTrusted() }

    static var hasFullDiskAccess: Bool {
        FileHandle(forReadingAtPath: UsernotedDatabaseProvider.databaseURL.path) != nil
    }

    static var calendarStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    static var cameraStatus: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .video) }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func requestCamera() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .video)
    }

    static func open(_ pane: Pane) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") else { return }
        NSWorkspace.shared.open(url)
    }
}
