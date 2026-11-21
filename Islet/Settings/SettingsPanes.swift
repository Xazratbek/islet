import CoreBluetooth
import ServiceManagement
import SwiftUI

// MARK: - General

struct GeneralSettingsPane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchError: String?

    var body: some View {
        Form {
            Section("Startup") {
                Toggle(isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Launch at login")
                        if let launchError {
                            Text(launchError).font(.caption).foregroundStyle(.red)
                        } else if SMAppService.mainApp.status == .requiresApproval {
                            Text("Approve Islet in System Settings → General → Login Items.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
                DescribedToggle(
                    title: "Show menu bar icon",
                    description: "When hidden, open the app again from Finder or Spotlight to reach Settings.",
                    isOn: $settings.showMenuBarIcon
                )
            }

            Section("Behavior") {
                DescribedToggle(title: "Open on hover", description: "Expand the island when the pointer reaches the notch. Otherwise click it.", isOn: $settings.openOnHover)
                LabeledContent("Hover delay") {
                    HStack(spacing: 12) {
                        Slider(value: $settings.hoverDelay, in: 0...0.8, step: 0.05)
                            .frame(width: 180)
                        Text("\(Int(settings.hoverDelay * 1000)) ms")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                .disabled(!settings.openOnHover)
                Toggle("Close when the pointer leaves", isOn: $settings.closeOnMouseExit)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Haptic feedback", description: "A gentle tap on the trackpad when the island opens.", isOn: $settings.hapticFeedback)
            }

            Section("Shortcut & gestures") {
                Picker("Open island shortcut", selection: $settings.hotkey) {
                    ForEach(HotkeyChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                DescribedToggle(title: "Swipe to change tracks", description: "Two-finger swipe left or right on the island skips to the next or previous song.", isOn: $settings.swipeGestures)
                DescribedToggle(title: "Scroll for volume", description: "Scroll up or down over the island to change the volume.", isOn: $settings.scrollVolume)
            }

            Section("Display") {
                Picker("Show island on", selection: $settings.displayChoice) {
                    ForEach(DisplayChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                Toggle("Show over full-screen apps", isOn: $settings.showOverFullscreen)
                    .toggleStyle(.switch)
                DescribedToggle(
                    title: "Show over the screen saver",
                    description: "Floats the island above the screen saver. macOS does not allow any app over the password lock screen, so it can't appear there.",
                    isOn: $settings.showOnLockScreen
                )
            }
        }
        .settingsPaneStyle()
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchError = nil
        } catch {
            launchError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Appearance

struct AppearanceSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Island") {
                Picker(selection: $settings.idleStyle) {
                    ForEach(IdleStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("When idle")
                        Text("A visible pill sits just outside the notch so you always know the island is there.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .pickerStyle(.menu)
                Picker("HUD style", selection: $settings.hudStyle) {
                    ForEach(HUDStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                LabeledContent("Expanded width") {
                    HStack(spacing: 12) {
                        Slider(value: $settings.expandedWidth, in: 580...760, step: 10)
                            .frame(width: 180)
                        Text("\(Int(settings.expandedWidth)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                Toggle("Drop shadow", isOn: $settings.enableShadow)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Hover bump", description: "The notch grows slightly under the pointer, like a press on iPhone.", isOn: $settings.hoverBump)
                DescribedToggle(title: "Tint from album art", description: "Visualizer, progress bar and lyrics use the artwork's color.", isOn: $settings.tintFromArtwork)
            }

            Section {
                previewButtons
            } header: {
                Text("Try it")
            } footer: {
                Text("Plays sample activities so you can see each animation without waiting for a real event.")
            }
        }
        .settingsPaneStyle()
    }

    private var previewButtons: some View {
        let rows = stride(from: 0, to: PreviewActivity.allCases.count, by: 4).map {
            Array(PreviewActivity.allCases[$0..<min($0 + 4, PreviewActivity.allCases.count)])
        }
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(row) { preview in
                        Button(preview.title) { preview.play(on: model) }
                    }
                }
            }
        }
        .controlSize(.small)
    }
}

// MARK: - Media

struct MediaSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared
    @State private var hasScreenRecording = AudioSpectrumService.hasPermission

    var body: some View {
        Form {
            Section {
                DescribedToggle(title: "Now Playing", description: "Album art, playback controls and audio output for Music, Spotify, browsers and any app that reports Now Playing.", isOn: $settings.mediaEnabled)
                LabeledContent("Status") {
                    if !settings.mediaEnabled {
                        Text("Off").foregroundStyle(.secondary)
                    } else if let info = model.nowPlaying.info {
                        Text("\(info.title)\(info.artist.isEmpty ? "" : " — \(info.artist)")")
                            .lineLimit(1)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.nowPlaying.isAvailable ? "Nothing playing" : "Unavailable")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Island") {
                DescribedToggle(title: "Compact player while playing", description: "Album art on the left of the notch, visualizer on the right.", isOn: $settings.showCompactMedia)
                DescribedToggle(title: "Song title under the notch", description: "Adds a \u{201C}\u{266A} Title \u{00B7} Artist\u{201D} line below the compact player.", isOn: $settings.showCompactTitle)
                    .disabled(!settings.showCompactMedia)
                DescribedToggle(title: "Mini player on hover", description: "Hovering the compact player shows artwork, progress and controls. Click it for the full island.", isOn: $settings.hoverMiniPlayer)
                    .disabled(!settings.showCompactMedia)
                Toggle("Animated visualizer", isOn: $settings.showVisualizer)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Music-reactive visualizer", description: "Bars follow the real audio. Uses Screen & System Audio Recording while music plays (macOS shows its recording indicator).", isOn: $settings.realVisualizer)
                    .disabled(!settings.showVisualizer)
                if settings.realVisualizer && settings.showVisualizer && !hasScreenRecording {
                    LabeledContent("Screen & System Audio Recording") {
                        HStack {
                            StatusBadge(isOK: false)
                            Button("Grant…") {
                                AudioSpectrumService.requestPermission()
                                Permissions.open(.screenRecording)
                            }
                        }
                    }
                }
                DescribedToggle(title: "Synced lyrics", description: "Fetched from LRCLIB when available for the current song.", isOn: $settings.showLyrics)
            }
            .disabled(!settings.mediaEnabled)
        }
        .settingsPaneStyle()
        .task {
            while !Task.isCancelled {
                hasScreenRecording = AudioSpectrumService.hasPermission
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
}

// MARK: - HUD

struct HUDSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared
    @State private var hasAccessibility = Permissions.hasAccessibility

    var body: some View {
        Form {
            Section {
                DescribedToggle(title: "Show HUD in the island", description: "Volume, brightness and keyboard backlight changes appear in the notch.", isOn: $settings.hudEnabled)
                DescribedToggle(title: "Replace system HUD", description: "Intercepts the volume and brightness keys so the macOS overlay never appears. Needs Accessibility.", isOn: $settings.replaceSystemHUD)
                    .disabled(!settings.hudEnabled)
                if settings.replaceSystemHUD && !hasAccessibility {
                    LabeledContent("Accessibility") {
                        HStack {
                            StatusBadge(isOK: false)
                            Button("Grant…") { Permissions.requestAccessibility() }
                        }
                    }
                }
            }
            Section("Style") {
                Picker("HUD style", selection: $settings.hudStyle) {
                    ForEach(HUDStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                Button("Preview") {
                    model.state.present(.hud(HUDActivity(kind: .volume, value: Double(model.audio.volume), isMuted: model.audio.isMuted)))
                }
                Toggle("Hide HUD while a Focus is on", isOn: $settings.hideHUDDuringFocus)
                    .toggleStyle(.switch)
            }
            .disabled(!settings.hudEnabled)
        }
        .settingsPaneStyle()
        .task {
            while !Task.isCancelled {
                hasAccessibility = Permissions.hasAccessibility
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
        .onChange(of: settings.replaceSystemHUD) { _, enabled in
            if enabled && !Permissions.hasAccessibility { Permissions.requestAccessibility() }
        }
    }
}

// MARK: - Battery

struct BatterySettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        let battery = model.battery
        Form {
            Section("Status") {
                LabeledContent("Charge") {
                    HStack(spacing: 8) {
                        Text("\(battery.level)%").monospacedDigit()
                        Text(battery.isCharging ? "Charging" : (battery.isPluggedIn ? "Plugged in" : "On battery"))
                            .foregroundStyle(.secondary)
                    }
                }
                if battery.isLowPowerMode {
                    LabeledContent("Low Power Mode") { Text("On").foregroundStyle(.yellow) }
                }
            }
            Section("Alerts") {
                Toggle("Battery alerts", isOn: $settings.batteryAlerts)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Charging animation", description: "Shows “Charging” beside the notch when you plug in.", isOn: $settings.showChargingActivity)
                    .disabled(!settings.batteryAlerts)
                Stepper(value: $settings.lowBatteryThreshold, in: 5...50, step: 5) {
                    LabeledContent("Low battery alert at", value: "\(settings.lowBatteryThreshold)%")
                }
                .disabled(!settings.batteryAlerts)
                Toggle("Show battery in expanded island", isOn: $settings.showBatteryInHeader)
                    .toggleStyle(.switch)
            }
        }
        .settingsPaneStyle()
    }
}

// MARK: - Widgets

struct WidgetSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("Clipboard history") {
                Toggle("Enable clipboard history", isOn: $settings.clipboardEnabled)
                    .toggleStyle(.switch)
                Stepper(value: $settings.clipboardLimit, in: 10...200, step: 10) {
                    LabeledContent("Keep", value: "\(settings.clipboardLimit) items")
                }
                .disabled(!settings.clipboardEnabled)
                DescribedToggle(title: "Paste after selecting", description: "Clicking an item also pastes it into the active app. Needs Accessibility.", isOn: $settings.clipboardPasteOnSelect)
                    .disabled(!settings.clipboardEnabled)
            }

            Section("File shelf") {
                DescribedToggle(title: "Enable shelf", description: "Drag files to the notch to park them, then drag them out or AirDrop them.", isOn: $settings.shelfEnabled)
                Toggle("Remove items after dragging out", isOn: $settings.shelfRemoveAfterDrag)
                    .toggleStyle(.switch)
                    .disabled(!settings.shelfEnabled)
            }

            Section("Calendar") {
                Toggle("Show calendar", isOn: $settings.calendarEnabled)
                    .toggleStyle(.switch)
                LabeledContent("Access") {
                    if model.calendar.hasAccess {
                        StatusBadge(isOK: true)
                    } else {
                        Button("Allow Calendar Access") { model.calendar.requestAccess() }
                    }
                }
                Toggle("Meeting reminders in the island", isOn: $settings.meetingAlerts)
                    .toggleStyle(.switch)
                    .disabled(!settings.calendarEnabled)
                Stepper(value: $settings.meetingAlertMinutes, in: 1...30) {
                    LabeledContent("Remind me", value: "\(settings.meetingAlertMinutes) min before")
                }
                .disabled(!settings.calendarEnabled || !settings.meetingAlerts)
            }

            Section("Live activities") {
                DescribedToggle(title: "Screenshot preview", description: "New screenshots appear in the island — drag them out, copy, AirDrop or add to the shelf.", isOn: $settings.screenshotPreview)
                DescribedToggle(title: "Download progress", description: "Safari, Chrome and Firefox downloads show a progress ring beside the notch.", isOn: $settings.downloadProgress)
                DescribedToggle(title: "Screen recording indicator", description: "A red dot while the screen is being captured. macOS can't tell a real recording from an app that merely watches the screen (annotation, cursor or mirroring tools), so this may show for those too — off by default.", isOn: $settings.screenRecordingIndicator)
                DescribedToggle(title: "AirPods battery", description: "Left, right and case levels as rings when headphones connect.", isOn: $settings.airpodsBattery)
                    .disabled(!settings.bluetoothAlerts)
            }

            Section("Weather") {
                Toggle("Show weather in the Home tab", isOn: $settings.weatherEnabled)
                    .toggleStyle(.switch)
                TextField("City", text: $settings.weatherCity, prompt: Text("Current location"))
                    .disabled(!settings.weatherEnabled)
                Toggle("Fahrenheit", isOn: $settings.weatherFahrenheit)
                    .toggleStyle(.switch)
                    .disabled(!settings.weatherEnabled)
                LabeledContent("Now") {
                    if let weather = model.weather.snapshot {
                        Text("\(Int(weather.temperature.rounded()))° \(WeatherService.description(for: weather.code))\(weather.place.isEmpty ? "" : " · " + weather.place)")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.weather.problem ?? "Loading…").foregroundStyle(.secondary)
                    }
                }
            }

            Section("To-Do") {
                DescribedToggle(title: "To-Do tab", description: "Add and check off reminders from the island. Synced with the Reminders app.", isOn: $settings.todoEnabled)
                LabeledContent("Reminders access") {
                    if model.reminders.hasAccess {
                        StatusBadge(isOK: true)
                    } else {
                        Button("Allow Reminders") { model.reminders.requestAccess() }
                    }
                }
            }

            Section("More") {
                Toggle("Timer", isOn: $settings.timerEnabled)
                    .toggleStyle(.switch)
                DescribedToggle(title: "Mirror", description: "Camera preview tab to check yourself before a call.", isOn: $settings.mirrorEnabled)
                DescribedToggle(title: "System stats", description: "A tab with live CPU/GPU temperature and fan RPM, read from the SMC.", isOn: $settings.systemStatsEnabled)
                DescribedToggle(title: "Focus alerts", description: "Shows when a Focus mode turns on or off. Needs Full Disk Access.", isOn: $settings.focusAlerts)
                DescribedToggle(title: "Bluetooth alerts", description: "AirPods, keyboards and other devices connecting or disconnecting.", isOn: $settings.bluetoothAlerts)
            }
        }
        .settingsPaneStyle()
    }
}

// MARK: - Permissions

struct PermissionsSettingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var accessibility = Permissions.hasAccessibility
    @State private var fullDiskAccess = Permissions.hasFullDiskAccess
    @State private var calendar = Permissions.calendarStatus == .fullAccess
    @State private var camera = Permissions.cameraStatus == .authorized
    @State private var bluetooth = BluetoothService.isAuthorized
    @State private var screenRecording = AudioSpectrumService.hasPermission
    @State private var reminders = RemindersService.authorizationStatus == .fullAccess
    @State private var microphone = MicrophoneCapture.permission == .authorized
    @State private var location = false

    var body: some View {
        Form {
            Section {
                row(
                    symbol: "bell.badge.fill", color: .red, title: "Full Disk Access",
                    detail: "Mirrors Telegram, WhatsApp and other notifications and calls, and reads Focus status.",
                    granted: fullDiskAccess
                ) {
                    Button("Open Settings") { Permissions.open(.fullDiskAccess) }
                }
                row(
                    symbol: "keyboard.fill", color: .blue, title: "Accessibility",
                    detail: "Replaces the volume/brightness HUD, answers calls from the island, pastes clipboard items.",
                    granted: accessibility
                ) {
                    Button("Grant…") {
                        Permissions.requestAccessibility()
                        Permissions.open(.accessibility)
                    }
                }
                row(
                    symbol: "calendar", color: .orange, title: "Calendar",
                    detail: "Today's agenda and meeting reminders with join links.",
                    granted: calendar
                ) {
                    Button("Allow") { model.calendar.requestAccess() }
                }
                row(
                    symbol: "camera.fill", color: .green, title: "Camera",
                    detail: "Mirror tab and the Face ID-style unlock animation. Frames never leave your Mac.",
                    granted: camera
                ) {
                    Button("Allow") {
                        Task { @MainActor in
                            if Permissions.cameraStatus == .notDetermined {
                                camera = await Permissions.requestCamera()
                            } else {
                                Permissions.open(.camera)
                            }
                        }
                    }
                }
                row(
                    symbol: "dot.radiowaves.left.and.right", color: .indigo, title: "Bluetooth",
                    detail: "Alerts when AirPods, keyboards and other devices connect.",
                    granted: bluetooth
                ) {
                    Button("Allow") {
                        if CBCentralManager.authorization == .notDetermined {
                            model.requestBluetoothAccess()
                        } else {
                            Permissions.open(.bluetooth)
                        }
                    }
                }
                row(
                    symbol: "waveform", color: .purple, title: "Screen & System Audio Recording",
                    detail: "Music-reactive visualizer and live call captions. Audio is analysed on this Mac; nothing is saved unless you turn on call transcripts.",
                    granted: screenRecording
                ) {
                    Button("Grant…") {
                        AudioSpectrumService.requestPermission()
                        Permissions.open(.screenRecording)
                    }
                }
                row(
                    symbol: "mic.fill", color: .pink, title: "Microphone",
                    detail: "Dictation, voice reminders and captioning your side of a call. Transcribed on this Mac.",
                    granted: microphone
                ) {
                    Button("Allow") {
                        Task { @MainActor in
                            if MicrophoneCapture.permission == .notDetermined {
                                microphone = await MicrophoneCapture.requestPermission()
                            } else {
                                Permissions.open(.microphone)
                            }
                        }
                    }
                }
                row(
                    symbol: "checklist", color: .orange, title: "Reminders",
                    detail: "The To-Do tab.",
                    granted: reminders
                ) {
                    Button("Allow") { model.reminders.requestAccess() }
                }
                row(
                    symbol: "location.fill", color: .blue, title: "Location",
                    detail: "Local weather. Not needed if you type a city in Widgets.",
                    granted: location
                ) {
                    Button("Allow") {
                        if model.weather.locationStatus == .notDetermined {
                            model.weather.requestLocationAccess()
                        } else {
                            Permissions.open(.location)
                        }
                    }
                }
            } header: {
                Text("Islet needs a few permissions")
            } footer: {
                Text("Accessibility powers the HUD replacement and answering Telegram/WhatsApp calls from the island. Grants stay valid across updates because Islet is signed with a local certificate.")
            }
        }
        .settingsPaneStyle()
        .task {
            while !Task.isCancelled {
                accessibility = Permissions.hasAccessibility
                fullDiskAccess = Permissions.hasFullDiskAccess
                calendar = Permissions.calendarStatus == .fullAccess
                camera = Permissions.cameraStatus == .authorized
                bluetooth = BluetoothService.isAuthorized
                screenRecording = AudioSpectrumService.hasPermission
                reminders = RemindersService.authorizationStatus == .fullAccess
                microphone = MicrophoneCapture.permission == .authorized
                location = [.authorizedAlways, .authorized].contains(model.weather.locationStatus)
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private func row<Action: View>(
        symbol: String, color: Color, title: String, detail: String, granted: Bool,
        @ViewBuilder action: () -> Action
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.gradient))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                StatusBadge(isOK: true)
            } else {
                action()
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - About

struct AboutSettingsPane: View {
    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Islet")
                            .font(.title2.weight(.semibold))
                        Text(AppVersion.displayString)
                            .foregroundStyle(.secondary)
                            .fontDesign(.monospaced)
                        Text("An iPhone-style Dynamic Island for the MacBook notch. Free, native, personal.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            Section("Inspired by") {
                LabeledContent("BoringNotch", value: "Media, lyrics, shelf, calendar")
                LabeledContent("Alcove", value: "Animation polish, live activities")
                LabeledContent("MediaMate", value: "HUD styles, Focus awareness")
                LabeledContent("DynamicLake Pro", value: "Clipboard, AirDrop, messenger alerts")
            }
        }
        .settingsPaneStyle()
    }
}
