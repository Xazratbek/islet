import Foundation
import IOKit.ps
import Observation

/// Internal battery state from IOKit power sources, with plug/low/full events.
@MainActor
@Observable
final class BatteryService {
    private(set) var hasBattery = false
    private(set) var level = 100
    private(set) var isCharging = false
    private(set) var isPluggedIn = false
    private(set) var isCharged = false
    private(set) var minutesRemaining: Int?
    private(set) var isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    @ObservationIgnored var onEvent: ((BatteryEvent) -> Void)?
    @ObservationIgnored private var runLoopSource: CFRunLoopSource?
    @ObservationIgnored private var didLoad = false

    func start() {
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let service = Unmanaged<BatteryService>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { service.refresh() }
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }

    private func refresh() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  (description["Type"] as? String) == "InternalBattery" else { continue }

            let current = description["Current Capacity"] as? Int ?? 0
            let max = description["Max Capacity"] as? Int ?? 100
            let newLevel = max > 0 ? Int((Double(current) / Double(max) * 100).rounded()) : current
            let newPlugged = (description["Power Source State"] as? String) == "AC Power"
            let newCharging = description["Is Charging"] as? Bool ?? false
            let newCharged = (description["Is Charged"] as? Bool ?? false) || (newPlugged && newLevel >= 100)
            let timeKey = newCharging ? "Time to Full Charge" : "Time to Empty"
            let minutes = description[timeKey] as? Int

            emitEvents(level: newLevel, plugged: newPlugged, charged: newCharged)

            hasBattery = true
            level = newLevel
            isPluggedIn = newPlugged
            isCharging = newCharging
            isCharged = newCharged
            minutesRemaining = (minutes ?? -1) > 0 ? minutes : nil
            didLoad = true
            return
        }
        hasBattery = false
    }

    private func emitEvents(level newLevel: Int, plugged: Bool, charged: Bool) {
        guard didLoad else { return }
        let threshold = AppSettings.shared.lowBatteryThreshold
        if plugged && !isPluggedIn {
            onEvent?(.charging(level: newLevel))
        } else if charged && !isCharged && plugged {
            onEvent?(.full)
        } else if !plugged {
            let crossed = { (mark: Int) in self.level > mark && newLevel <= mark }
            if crossed(threshold) || crossed(10) || crossed(5) {
                onEvent?(.low(level: newLevel))
            }
        }
    }
}
