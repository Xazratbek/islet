import AppKit
import EventKit
import Observation
import SwiftUI

struct CalendarEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: Color
    let location: String?
    let meetingURL: URL?
}

/// Today/selected-day agenda from EventKit, plus "meeting starts soon" alerts with join links.
@MainActor
@Observable
final class CalendarService {
    private(set) var authorization = EKEventStore.authorizationStatus(for: .event)
    private(set) var selectedDate = Calendar.current.startOfDay(for: Date())
    private(set) var events: [CalendarEvent] = []

    @ObservationIgnored var onMeetingAlert: ((MeetingAlert) -> Void)?
    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var alertedIDs: Set<String> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isStarted = false

    var hasAccess: Bool { authorization == .fullAccess }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rollOverDayIfNeeded()
                self?.checkUpcomingMeetings()
            }
        }
        refresh()
    }

    func requestAccess() {
        Task {
            _ = try? await store.requestFullAccessToEvents()
            authorization = EKEventStore.authorizationStatus(for: .event)
            refresh()
        }
    }

    func select(_ date: Date) {
        selectedDate = Calendar.current.startOfDay(for: date)
        refresh()
    }

    func refresh() {
        authorization = EKEventStore.authorizationStatus(for: .event)
        guard hasAccess, AppSettings.shared.calendarEnabled else {
            events = []
            return
        }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: selectedDate)!
        events = fetch(from: selectedDate, to: end)
        checkUpcomingMeetings()
    }

    func open(_ event: CalendarEvent) {
        let interval = event.start.timeIntervalSinceReferenceDate
        if let url = URL(string: "ical://ekevent/\(event.id)?method=show&options=more") {
            if !NSWorkspace.shared.open(url), let fallback = URL(string: "calshow:\(interval)") {
                NSWorkspace.shared.open(fallback)
            }
        }
    }

    private func fetch(from start: Date, to end: Date) -> [CalendarEvent] {
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .sorted { lhs, rhs in
                if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
                return lhs.startDate < rhs.startDate
            }
            .map { event in
                CalendarEvent(
                    id: event.eventIdentifier ?? UUID().uuidString,
                    title: event.title ?? "Untitled",
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    color: event.calendar.map { Color(cgColor: $0.cgColor) } ?? .blue,
                    location: event.location,
                    meetingURL: Self.meetingURL(in: event)
                )
            }
    }

    private func rollOverDayIfNeeded() {
        let today = Calendar.current.startOfDay(for: Date())
        if selectedDate < today && Calendar.current.isDate(selectedDate, inSameDayAs: today.addingTimeInterval(-86_400)) {
            select(today)
        }
    }

    private func checkUpcomingMeetings() {
        let settings = AppSettings.shared
        guard hasAccess, settings.calendarEnabled, settings.meetingAlerts else { return }
        let now = Date()
        let window = now.addingTimeInterval(Double(settings.meetingAlertMinutes) * 60)
        for event in fetch(from: now.addingTimeInterval(-60), to: window.addingTimeInterval(60))
        where !event.isAllDay && event.start > now && event.start <= window && !alertedIDs.contains(event.id) {
            alertedIDs.insert(event.id)
            onMeetingAlert?(MeetingAlert(id: event.id, title: event.title, start: event.start, link: event.meetingURL, color: event.color))
        }
    }

    private static let meetingPattern = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"]*(zoom\.us|meet\.google\.com|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|facetime\.apple\.com|meet\.jit\.si|telemost\.yandex\.ru)[^\s<>"]*"#,
        options: [.caseInsensitive]
    )

    private static func meetingURL(in event: EKEvent) -> URL? {
        let candidates = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }
        for text in candidates {
            let range = NSRange(text.startIndex..., in: text)
            if let match = meetingPattern.firstMatch(in: text, range: range),
               let swiftRange = Range(match.range, in: text) {
                return URL(string: String(text[swiftRange]))
            }
        }
        return nil
    }
}
