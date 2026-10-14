import AppKit
import Observation

/// Countdown timer that lives in the compact island while running.
@MainActor
@Observable
final class TimerService {
    private(set) var endDate: Date?
    private(set) var pausedRemaining: TimeInterval?
    private(set) var totalDuration: TimeInterval = 0

    @ObservationIgnored var onFinish: (() -> Void)?
    @ObservationIgnored private var finishTask: Task<Void, Never>?

    var isActive: Bool { endDate != nil || pausedRemaining != nil }
    var isPaused: Bool { pausedRemaining != nil }

    func remaining(at date: Date = .now) -> TimeInterval {
        if let pausedRemaining { return pausedRemaining }
        guard let endDate else { return 0 }
        return max(0, endDate.timeIntervalSince(date))
    }

    func progress(at date: Date = .now) -> Double {
        guard totalDuration > 0 else { return 0 }
        return 1 - remaining(at: date) / totalDuration
    }

    func start(minutes: Double) {
        totalDuration = minutes * 60
        pausedRemaining = nil
        endDate = Date().addingTimeInterval(totalDuration)
        scheduleFinish()
    }

    func addMinute() {
        totalDuration += 60
        if let pausedRemaining {
            self.pausedRemaining = pausedRemaining + 60
        } else if let endDate {
            self.endDate = endDate.addingTimeInterval(60)
            scheduleFinish()
        }
    }

    func togglePause() {
        if let pausedRemaining {
            endDate = Date().addingTimeInterval(pausedRemaining)
            self.pausedRemaining = nil
            scheduleFinish()
        } else if endDate != nil {
            pausedRemaining = remaining()
            endDate = nil
            finishTask?.cancel()
        }
    }

    func cancel() {
        finishTask?.cancel()
        endDate = nil
        pausedRemaining = nil
        totalDuration = 0
    }

    private func scheduleFinish() {
        finishTask?.cancel()
        let delay = remaining()
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.endDate = nil
            self.pausedRemaining = nil
            NSSound(named: "Glass")?.play()
            self.onFinish?()
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval.rounded(.up))
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }
}
