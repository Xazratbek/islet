import AppKit
import Observation

/// Filters mirrored notifications (allowed apps, Focus, frontmost app) and classifies calls.
@MainActor
@Observable
final class NotificationService {
    private(set) var isAuthorized = false
    private(set) var recent: [IslandNotification] = []

    @ObservationIgnored var onPresent: ((IslandNotification) -> Void)?
    @ObservationIgnored var isFocusActive: () -> Bool = { false }
    @ObservationIgnored private let provider: NotificationMirrorProvider = UsernotedDatabaseProvider()
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var isStarted = false

    func start() {
        guard !isStarted else { return }
        isStarted = true
        provider.onNotifications = { @Sendable [weak self] notifications in
            Task { @MainActor in self?.handle(notifications) }
        }
        connect()
    }

    func stop() {
        isStarted = false
        retryTimer?.invalidate()
        retryTimer = nil
        provider.stop()
        isAuthorized = false
    }

    /// Retries until Full Disk Access is granted, then stays connected.
    private func connect() {
        isAuthorized = provider.start()
        IsletLog.write("notif", "provider.start() → authorized=\(isAuthorized) (Full Disk Access \(isAuthorized ? "OK" : "MISSING"))")
        guard !isAuthorized else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isStarted else { return }
                if self.provider.start() {
                    self.isAuthorized = true
                    IsletLog.write("notif", "provider.start() retry → authorized (Full Disk Access granted)")
                    self.retryTimer?.invalidate()
                    self.retryTimer = nil
                }
            }
        }
    }

    func isRecordActive(_ id: Int64) -> Bool {
        provider.recordExists(id)
    }

    func clearRecent() {
        recent.removeAll()
    }

    // MARK: - Filtering

    private func handle(_ notifications: [RawNotification]) {
        let settings = AppSettings.shared
        guard settings.notificationsEnabled else { return }

        for raw in notifications {
            guard isAllowed(raw.bundleID) else {
                IsletLog.write("notif", "skip (app not allowed): \(raw.bundleID)")
                continue
            }

            let kind = settings.detectCalls ? Self.classify(raw) : .message
            let isFrontmost = AppInfo.frontmostBundleID?.caseInsensitiveCompare(raw.bundleID) == .orderedSame
            if kind != .call && settings.hideWhenAppActive && isFrontmost {
                IsletLog.write("notif", "skip (app frontmost): \(raw.bundleID)")
                continue
            }
            if kind != .call && settings.respectFocus && isFocusActive() {
                IsletLog.write("notif", "skip (Focus active): \(raw.bundleID)")
                continue
            }

            // Never silently drop an allowed message — if the record carried no text
            // (preview hidden, grouped, reaction…), still surface its arrival in the island.
            let title = raw.title.isEmpty ? AppInfo.name(for: raw.bundleID) : raw.title
            let body = (raw.title.isEmpty && raw.body.isEmpty) ? "New message" : raw.body

            let notification = IslandNotification(
                id: raw.recordID,
                bundleID: raw.bundleID,
                title: title,
                subtitle: raw.subtitle,
                body: body,
                date: raw.date,
                kind: kind
            )
            recent.insert(notification, at: 0)
            if recent.count > 40 { recent.removeLast(recent.count - 40) }
            IsletLog.write("notif", "present \(kind) \(raw.bundleID) title=\"\(title.prefix(30))\" body.len=\(raw.body.count)")
            onPresent?(notification)
        }
    }

    private func isAllowed(_ bundleID: String) -> Bool {
        if bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") == .orderedSame { return false }
        let settings = AppSettings.shared
        if settings.notificationAllApps { return true }
        return settings.notificationApps.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    // MARK: - Call detection

    private static let missedPattern = try! NSRegularExpression(
        pattern: #"missed|пропущ|o['‘’ʻ`]?tkazib yuborilgan|javobsiz|qabul qilinmagan"#,
        options: [.caseInsensitive]
    )

    private static let callPattern = try! NSRegularExpression(
        pattern: #"incoming (voice |video |audio )?call|is calling|calling you|wants to facetime|(voice|video|audio) call|facetime (audio|video)|входящий|звонок|видеозвонок|аудиозвонок|qo['‘’ʻ`]?ng['‘’ʻ`]?iroq|chaqir"#,
        options: [.caseInsensitive]
    )

    private static func classify(_ raw: RawNotification) -> IslandNotification.Kind {
        let text = [raw.title, raw.subtitle, raw.body, raw.category].joined(separator: " ")
        let range = NSRange(text.startIndex..., in: text)
        let category = raw.category.lowercased()
        let looksLikeCall = category.contains("call") || callPattern.firstMatch(in: text, range: range) != nil
        guard looksLikeCall else { return .message }
        return missedPattern.firstMatch(in: text, range: range) != nil ? .missedCall : .call
    }
}
