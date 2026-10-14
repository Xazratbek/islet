import Foundation
import AppKit
import CoreGraphics
import Observation

/// Which lock/wake signal fired most recently. Adapted from jonnyoo/glance (MIT).
enum LockEventKind {
    case screenLocked
    case screenUnlocked
    case willSleep
    /// Display turned back on — system sleep, display sleep, or the screensaver stopping.
    case wake
}

@Observable
@MainActor
final class LockMonitor {
    /// NOT trustworthy alone (any same-user process can post these, and we can be suspended before
    /// delivery). Trigger/UI signal only — re-derive the real state with `isScreenActuallyLocked()`.
    private(set) var isScreenLocked = false
    private(set) var wakeEventCount = 0
    /// True from willSleep until the next wake; `screenIsLocked` fires ~150ms before suspend finishes,
    /// so skip acting on a lock while this is true and wait for the wake trigger instead.
    private(set) var isSleeping = false
    private(set) var lastEvent: LockEventKind?
    private(set) var eventCount = 0

    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    init() { startMonitoring() }

    deinit {
        let distributed = DistributedNotificationCenter.default()
        distributedObservers.forEach { distributed.removeObserver($0) }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { workspace.removeObserver($0) }
    }

    private func startMonitoring() {
        let distributed = DistributedNotificationCenter.default()
        distributedObservers.append(distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isScreenLocked = true; self?.record(.screenLocked) }
        })
        distributedObservers.append(distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isScreenLocked = false; self?.record(.screenUnlocked) }
        })
        // Keyboard taps are suppressed on the lock screen (Secure Event Input), so this stands in for
        // "screensaver dismissed."
        distributedObservers.append(distributed.addObserver(forName: .init("com.apple.screensaver.didstop"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.record(.wake) }
        })

        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.isSleeping = true; self?.record(.willSleep) }
        })
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordWake() }
        })
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordWake() }
        })
    }

    private func recordWake() { isSleeping = false; wakeEventCount += 1; record(.wake) }
    private func record(_ kind: LockEventKind) { lastEvent = kind; eventCount += 1 }

    /// Authoritative lock state from the CoreGraphics session server (not a spoofable notification).
    nonisolated static func isScreenActuallyLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }
}
