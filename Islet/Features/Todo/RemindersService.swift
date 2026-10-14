import AppKit
import EventKit
import Observation
import SwiftUI

/// Incomplete reminders from the Reminders app, with add/complete written straight back to it.
@MainActor
@Observable
final class RemindersService {
    struct Item: Identifiable, Equatable {
        let id: String
        var title: String
        var due: Date?
        var color: Color
        var isCompleted = false
    }

    private(set) var items: [Item] = []
    private(set) var hasAccess = false

    @ObservationIgnored private let store = EKEventStore()
    @ObservationIgnored private var observer: NSObjectProtocol?

    static var authorizationStatus: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .reminder) }

    func start() {
        hasAccess = Self.authorizationStatus == .fullAccess
        guard hasAccess else { return }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
    }

    func requestAccess() {
        Task {
            let granted = (try? await store.requestFullAccessToReminders()) ?? false
            hasAccess = granted
            if granted { start() }
        }
    }

    func refresh() {
        guard hasAccess else { return }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        store.fetchReminders(matching: predicate) { [weak self] reminders in
            let mapped: [Item] = (reminders ?? [])
                .sorted { lhs, rhs in
                    switch (lhs.dueDateComponents?.date, rhs.dueDateComponents?.date) {
                    case let (l?, r?): return l < r
                    case (.some, nil): return true
                    case (nil, .some): return false
                    default: return (lhs.creationDate ?? .distantPast) > (rhs.creationDate ?? .distantPast)
                    }
                }
                .prefix(30)
                .map { reminder in
                    Item(
                        id: reminder.calendarItemIdentifier,
                        title: reminder.title ?? "",
                        due: reminder.dueDateComponents?.date,
                        color: reminder.calendar.map { Color(cgColor: $0.cgColor) } ?? .orange
                    )
                }
            Task { @MainActor in
                guard let self else { return }
                // Keep just-checked rows visible until their animation finishes.
                let checking = self.items.filter(\.isCompleted)
                self.items = mapped + checking.filter { done in !mapped.contains { $0.id == done.id } }
            }
        }
    }

    func add(_ title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasAccess, !trimmed.isEmpty, let calendar = store.defaultCalendarForNewReminders() else { return }
        let reminder = EKReminder(eventStore: store)
        reminder.title = trimmed
        reminder.calendar = calendar
        do {
            try store.save(reminder, commit: true)
            items.insert(Item(id: reminder.calendarItemIdentifier, title: trimmed, due: nil, color: Color(cgColor: calendar.cgColor)), at: 0)
        } catch {
            NSSound.beep()
        }
    }

    func complete(_ item: Item) {
        guard let reminder = store.calendarItem(withIdentifier: item.id) as? EKReminder else { return }
        reminder.isCompleted = true
        guard (try? store.save(reminder, commit: true)) != nil else { return }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { items[index].isCompleted = true }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            withAnimation(.smooth(duration: 0.3)) { self?.items.removeAll { $0.id == item.id } }
        }
    }

    func openApp() {
        AppInfo.open(bundleID: "com.apple.reminders")
    }
}
