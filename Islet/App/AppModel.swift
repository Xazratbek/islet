import AppKit
import Observation

/// Owns every service and routes their events into the island's state manager.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    let settings = AppSettings.shared
    let state = NotchStateManager()
    let nowPlaying = NowPlayingService()
    let lyrics = LyricsService()
    let spectrum = AudioSpectrumService()
    let audio = AudioDeviceService()
    let battery = BatteryService()
    let clipboard = ClipboardService()
    let shelf = ShelfService()
    let calendar = CalendarService()
    let notifications = NotificationService()
    let calls = CallMonitor()
    let focus = FocusService()
    let timer = TimerService()
    let downloads = DownloadMonitor()
    let weather = WeatherService()
    let reminders = RemindersService()
    let screenRecording = ScreenRecordingMonitor()
    let smc = SMCService()
    let fans = FanController()
    /// Parakeet v3 speech-to-text, shared by dictation, call captions and voice reminders.
    let speech: SpeechEngine
    let dictation: DictationService
    let captions: CallCaptionService

    @ObservationIgnored private(set) var hud: HUDController!
    @ObservationIgnored private let bluetooth = BluetoothService()
    @ObservationIgnored private let screenshots = ScreenshotWatcher()
    @ObservationIgnored private let hotkey = HotkeyManager()
    @ObservationIgnored private var unlock: UnlockAnimator!
    @ObservationIgnored private(set) var faceUnlock: FaceUnlockCoordinator!
    @ObservationIgnored private var unlockOverlay: IslandUnlockOverlay!
    @ObservationIgnored private var callWatchTask: Task<Void, Never>?
    @ObservationIgnored private let dictationHotkey = DictationHotkey()
    @ObservationIgnored private var dictationHotkeyRetry: Task<Void, Never>?

    private init() {
        let speech = SpeechEngine()
        self.speech = speech
        dictation = DictationService(engine: speech)
        captions = CallCaptionService(engine: speech)
    }

    func start() {
        hud = HUDController(model: self)
        unlock = UnlockAnimator(model: self)

        // Real camera-based lock-screen unlock (glance-style): shows the Face ID scanner on the
        // SkyLight lock-screen island, recognizes the enrolled face, then types the stored password.
        faceUnlock = FaceUnlockCoordinator()
        unlockOverlay = IslandUnlockOverlay(state: state)
        faceUnlock.overlay = unlockOverlay
        // Load the session key into memory (no prompt) so the password can be read on the lock screen.
        SecureCredentialManager.ensureSessionLoaded()
        FaceEnrollmentStore.shared.reloadIfUnlocked()
        fans.smc = smc
        // Clear any fan still forced from a previous run that didn't exit cleanly (crash/force-quit).
        if fans.isHelperInstalled { fans.setAllAuto() }

        state.compactProvider = { [unowned self] in
            if dictation.isActive { return .dictation }
            if calls.ongoing != nil { return .call }
            if settings.screenRecordingIndicator && screenRecording.isRecording { return .recording }
            if settings.downloadProgress && downloads.isActive { return .download }
            if settings.timerEnabled && timer.isActive { return .timer }
            if settings.mediaEnabled && settings.showCompactMedia && nowPlaying.showsCompact { return .music }
            return nil
        }

        nowPlaying.onTrackChange = { [unowned self] info in lyrics.update(for: info) }
        lyrics.elapsedProvider = { [weak self] in self?.nowPlaying.info.map { $0.elapsed(at: Date()) } }
        state.compactMusicLyricWidth = { [weak self] in
            guard let self else { return nil }
            guard self.settings.showLyrics, self.settings.mediaEnabled, self.settings.showCompactMedia,
                  let line = self.lyrics.compactLine, !line.isEmpty else { return nil }
            return self.lyrics.compactLineWidth
        }
        state.compactTextWidth = { [weak self] activity in
            guard let self else { return nil }
            switch activity {
            case .dictation: return CompactDictationView.textWidth(self.dictation.displayText)
            case .call: return CallCaptionLine.textWidth(self.captions)
            default: return nil
            }
        }

        battery.onEvent = { [unowned self] event in
            guard settings.batteryAlerts else { return }
            if case .charging = event, !settings.showChargingActivity { return }
            state.present(.battery(event))
        }

        focus.onChange = { [unowned self] event in
            guard settings.focusAlerts else { return }
            state.present(.focus(event))
        }

        bluetooth.onEvent = { [unowned self] event in
            guard settings.bluetoothAlerts else { return }
            state.present(.bluetooth(event))
        }

        calendar.onMeetingAlert = { [unowned self] alert in
            state.present(.meeting(alert))
        }

        timer.onFinish = { [unowned self] in
            state.present(.timerDone)
        }

        screenshots.onScreenshot = { [unowned self] item in
            guard settings.screenshotPreview else { return }
            state.present(.screenshot(item))
        }

        downloads.onFinished = { [unowned self] item in
            guard settings.downloadProgress else { return }
            state.present(.downloadDone(item))
        }

        calls.onIncoming = { [unowned self] call in
            guard settings.detectCalls else { return }
            state.present(.call(call))
        }
        calls.onIncomingEnded = { [unowned self] id in
            state.dismiss { activity in
                if case .call(let call) = activity { return call.id == id }
                return false
            }
        }

        notifications.isFocusActive = { [unowned self] in focus.isActive }
        notifications.onPresent = { [unowned self] notification in
            switch notification.kind {
            case .call:
                // The call window already raised its own (answerable) card.
                guard !calls.isRinging(bundleID: notification.bundleID) else { return }
                let call = IncomingCall(
                    id: "n\(notification.id)",
                    bundleID: notification.bundleID,
                    caller: notification.title,
                    detail: notification.body.isEmpty || notification.body.count > 40 ? "Incoming call" : notification.body,
                    isVideo: "\(notification.title) \(notification.body)".lowercased().contains("video"),
                    canAnswer: false
                )
                state.present(.call(call))
                watchCall(call, recordID: notification.id)
            case .message, .missedCall:
                state.present(.notification(notification))
            }
        }

        hotkey.action = { [unowned self] in state.toggle() }
        hotkey.keyboardBrightnessUp = { [unowned self] in hud.adjustKeyboardBrightness(up: true) }
        hotkey.keyboardBrightnessDown = { [unowned self] in hud.adjustKeyboardBrightness(up: false) }

        dictation.onReminder = { [unowned self] text in reminders.addSpoken(text) }
        dictationHotkey.handler = { [unowned self] event in handleDictationKey(event) }

        if settings.mediaEnabled { nowPlaying.start(); lyrics.startLineTracking() }
        audio.start()
        battery.start()
        clipboard.start()
        shelf.load()
        focus.start()
        unlock.start()
        startOptionalServices()
        hud.refresh()
        hotkey.apply(settings.hotkey)
        observeSettings()
        observeSpectrumDemand()
        applyVoiceSettings()
        observeCaptionDemand()
    }

    private func startOptionalServices() {
        if settings.calendarEnabled { calendar.start() }
        if settings.notificationsEnabled { notifications.start() }
        if settings.bluetoothAlerts { bluetooth.start() }
        if settings.callWindowDetection && settings.detectCalls { calls.start() } else { calls.stop() }
        if settings.screenshotPreview { screenshots.start() } else { screenshots.stop() }
        if settings.downloadProgress { downloads.start() } else { downloads.stop() }
        if settings.weatherEnabled { weather.start() } else { weather.stop() }
        if settings.todoEnabled { reminders.start() }
        if settings.screenRecordingIndicator { screenRecording.start() } else { screenRecording.stop() }
        if settings.systemStatsEnabled { smc.start() } else { smc.stop() }
    }

    func requestBluetoothAccess() {
        bluetooth.requestAuthorization()
        Task { [weak self] in
            for _ in 0..<120 {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                if BluetoothService.isAuthorized {
                    if self.settings.bluetoothAlerts { self.bluetooth.start() }
                    return
                }
            }
        }
    }

    func startFaceSetup() {
        state.beginFaceSetup()
    }

    /// Shows the real Face Unlock animation on demand (for the Preview button in settings).
    func previewFaceUnlock() {
        state.present(.unlock(.scanning))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.0))
            self?.state.present(.unlock(.recognized))
        }
    }

    func previewUnlock() {
        unlock.play()
    }

    func stop() {
        nowPlaying.stop()
        lyrics.stopLineTracking()
        notifications.stop()
        bluetooth.stop()
        calls.stop()
        spectrum.stop()
        dictation.cancel()
        captions.stop()
        downloads.stop()
        screenRecording.stop()
        smc.stop()
        fans.revertOnQuit()
    }

    /// Dismisses a notification-detected call card once usernoted removes it (answered/ended).
    private func watchCall(_ call: IncomingCall, recordID: Int64) {
        callWatchTask?.cancel()
        callWatchTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                guard let self else { return }
                guard case .call(let current)? = self.state.current, current.id == call.id else { return }
                if !self.notifications.isRecordActive(recordID) {
                    self.state.dismiss { activity in
                        if case .call(let other) = activity { return other.id == call.id }
                        return false
                    }
                    return
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    /// Real visualizer runs only while music plays and something can show it.
    private func observeSpectrumDemand() {
        withObservationTracking {
            let shouldRun = settings.realVisualizer && settings.showVisualizer && settings.mediaEnabled && nowPlaying.isPlaying
            spectrum.update(shouldRun: shouldRun)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSpectrumDemand() }
        }
    }

    private func observeSettings() {
        withObservationTracking {
            _ = settings.mediaEnabled
            _ = settings.hudEnabled
            _ = settings.replaceSystemHUD
            _ = settings.notificationsEnabled
            _ = settings.calendarEnabled
            _ = settings.bluetoothAlerts
            _ = settings.showLyrics
            _ = settings.detectCalls
            _ = settings.callWindowDetection
            _ = settings.screenshotPreview
            _ = settings.downloadProgress
            _ = settings.screenRecordingIndicator
            _ = settings.systemStatsEnabled
            _ = settings.weatherEnabled
            _ = settings.weatherCity
            _ = settings.weatherFahrenheit
            _ = settings.todoEnabled
            _ = settings.hotkey
            _ = settings.dictationEnabled
            _ = settings.dictationKey
            _ = settings.callCaptions
            _ = settings.voiceReminders
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applySettings()
                self.observeSettings()
            }
        }
    }

    private func applySettings() {
        settings.mediaEnabled ? nowPlaying.start() : nowPlaying.stop()
        settings.mediaEnabled ? lyrics.startLineTracking() : lyrics.stopLineTracking()
        settings.notificationsEnabled ? notifications.start() : notifications.stop()
        settings.bluetoothAlerts ? bluetooth.start() : bluetooth.stop()
        startOptionalServices()
        calendar.refresh()
        if settings.weatherEnabled { weather.refresh() }
        lyrics.update(for: nowPlaying.info)
        hud.refresh()
        hotkey.apply(settings.hotkey)
        applyVoiceSettings()
    }

    // MARK: - Voice (Parakeet)

    /// Keeps the model loaded only while a voice feature is on, and the dictation key armed.
    private func applyVoiceSettings() {
        settings.anyVoiceFeature ? speech.prepare() : speech.unload()
        let key: DictationKey = settings.dictationEnabled || settings.voiceReminders ? settings.dictationKey : .off
        dictationHotkeyRetry?.cancel()
        if !dictationHotkey.apply(key) {
            // The event tap needs Accessibility; arm it as soon as that's granted.
            IsletLog.write("voice", "dictation key waiting for Accessibility")
            dictationHotkeyRetry = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard let self else { return }
                    if self.dictationHotkey.apply(key) { return }
                }
            }
        }
        if !settings.dictationEnabled && dictation.target == .paste { dictation.cancel() }
    }

    private func handleDictationKey(_ event: DictationHotkey.Event) {
        switch event {
        case .press(let reminder):
            let target: DictationService.Target = reminder ? .reminder : .paste
            guard target == .reminder ? settings.voiceReminders : settings.dictationEnabled else {
                dictationHotkey.clearLatch()
                return
            }
            // The text goes to the app under the island, so get the panel out of the way.
            if state.isExpanded { state.collapse() }
            dictation.start(target: target)
        case .shift:
            if settings.voiceReminders { dictation.setTarget(.reminder) }
        case .latch:
            dictation.latch()
            if !dictation.isListening { dictationHotkey.clearLatch() }
        case .release:
            dictation.finish()
        case .cancel:
            dictationHotkey.clearLatch()
            dictation.cancel()
        }
    }

    /// Captions run while a call is in progress and the feature is on.
    private func observeCaptionDemand() {
        withObservationTracking {
            let call = settings.callCaptions ? calls.ongoing : nil
            captions.update(call: call, includeMe: settings.callCaptionsIncludeMe)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeCaptionDemand() }
        }
    }
}
