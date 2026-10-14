import AppKit
import ApplicationServices
import Observation

struct OngoingCall: Equatable {
    let id: String
    let bundleID: String
    let caller: String
    let isVideo: Bool
    let startDate: Date
}

/// Incoming and ongoing calls from messenger call windows (see `CallWindowScanner`).
/// Needs Accessibility; without it, calls are only detected from notifications.
@MainActor
@Observable
final class CallMonitor {
    private(set) var ongoing: OngoingCall?

    @ObservationIgnored var onIncoming: ((IncomingCall) -> Void)?
    @ObservationIgnored var onIncomingEnded: ((String) -> Void)?
    @ObservationIgnored private let scanner = CallWindowScanner()
    @ObservationIgnored private let visual = VisualCallDetector()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var incoming: [String: IncomingCall] = [:]
    /// Stable per-call start times. A call window briefly drops off the on-screen list during
    /// Mission Control / a space switch; reusing the stored start keeps the in-call timer from
    /// restarting at 0 each time the user three-finger-swipes.
    @ObservationIgnored private var callStartDates: [String: Date] = [:]

    func start() {
        guard timer == nil else { return }
        scanner.onEvent = { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        visual.onEvent = { [weak self] event in self?.handle(event) }
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        scanner.reset()
        incoming.removeAll()
        callStartDates.removeAll()
        ongoing = nil
    }

    /// True while a window-detected call from this app is ringing (so the notification copy is skipped).
    func isRinging(bundleID: String) -> Bool {
        incoming.values.contains { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func answer(_ call: IncomingCall) {
        press(.accept, callID: call.id)
    }

    func decline(_ call: IncomingCall) {
        press(.decline, callID: call.id)
    }

    func hangUp() {
        guard let ongoing else { return }
        press(.hangUp, callID: ongoing.id)
    }

    func showCallWindow() {
        guard let ongoing else { return }
        if ongoing.id.hasPrefix("v") {
            visual.raise(callID: ongoing.id)
        } else {
            scanner.raise(callID: ongoing.id)
        }
    }

    private func press(_ control: CallWindowScanner.Control, callID: String) {
        if callID.hasPrefix("v") {
            visual.press(control, callID: callID)
        } else {
            scanner.press(control, callID: callID)
        }
    }

    private var lastHeartbeat = Date.distantPast
    private var loggedNoAX = false

    private func tick() {
        guard AXIsProcessTrusted() else {
            if !loggedNoAX { loggedNoAX = true; IsletLog.write("calls", "tick skipped: Accessibility not trusted") }
            return
        }
        loggedNoAX = false
        let targets = NSWorkspace.shared.runningApplications.compactMap { app -> (pid: pid_t, bundleID: String)? in
            guard let bundleID = app.bundleIdentifier, CallWindowScanner.isCallApp(bundleID) else { return nil }
            return (app.processIdentifier, bundleID)
        }
        if Date().timeIntervalSince(lastHeartbeat) > 8 {
            lastHeartbeat = Date()
            IsletLog.write("calls", "heartbeat: callApps running = \(targets.map { $0.bundleID })")
        }
        guard !targets.isEmpty || !incoming.isEmpty || ongoing != nil else { return }
        scanner.scan(targets)
        // Apps whose call controls Accessibility already sees don't need OCR.
        let handled = Set((incoming.values.map(\.bundleID) + [ongoing?.bundleID].compactMap { $0 })
            .map { $0.lowercased() })
            .subtracting(visualBundles)
        visual.tick(targets, skipping: handled)
    }

    /// Bundles whose current call came from the OCR detector.
    private var visualBundles: Set<String> {
        Set(incoming.values.filter { $0.id.hasPrefix("v") }.map { $0.bundleID.lowercased() }
            + (ongoing.map { $0.id.hasPrefix("v") ? [$0.bundleID.lowercased()] : [] } ?? []))
    }

    private func handle(_ event: CallWindowScanner.Event) {
        switch event {
        case .incoming(let call):
            // The same ring seen by both detectors: keep the first.
            guard incoming[call.id] == nil, !isRinging(bundleID: call.bundleID) else { return }
            incoming[call.id] = call
            onIncoming?(call)
        case .ongoing(let id, let bundleID, let caller, let isVideo):
            if incoming.removeValue(forKey: id) != nil { onIncomingEnded?(id) }
            let start = callStartDates[id] ?? Date()
            callStartDates[id] = start
            if ongoing?.id != id {
                ongoing = OngoingCall(id: id, bundleID: bundleID, caller: caller, isVideo: isVideo, startDate: start)
            }
        case .ended(let id):
            if incoming.removeValue(forKey: id) != nil { onIncomingEnded?(id) }
            if ongoing?.id == id { ongoing = nil }
            // Keep the start time briefly: if the same window reappears right after (Mission
            // Control, space switch), the timer resumes instead of resetting to 0.
            scheduleStartDateCleanup(for: id)
        }
    }

    private func scheduleStartDateCleanup(for id: String) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.ongoing?.id != id else { return }
            self.callStartDates.removeValue(forKey: id)
        }
    }

    #if DEBUG
    func dumpWindows(to url: URL) {
        let targets = NSWorkspace.shared.runningApplications.compactMap { app -> (pid: pid_t, bundleID: String)? in
            guard let bundleID = app.bundleIdentifier, CallWindowScanner.isCallApp(bundleID) else { return nil }
            return (app.processIdentifier, bundleID)
        }
        scanner.dump(targets, to: url)
    }
    #endif
}
