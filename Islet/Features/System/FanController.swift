import AppKit
import Observation

/// Drives fan speed through the setuid `IsletFanHelper` (SMC writes need root). The helper is
/// installed once with an admin prompt; after that, forcing an RPM or returning to auto runs it
/// without further prompts.
///
/// Safety: while any fan is forced, a watchdog re-asserts the target every few seconds and, if the
/// CPU/GPU gets too hot, hands every fan back to the system automatically. All fans are returned to
/// auto when the app quits.
@MainActor
@Observable
final class FanController {
    private(set) var manual: [Int: Int] = [:]      // fan index → forced RPM
    private(set) var isHelperInstalled = false
    private(set) var lastMessage: String?

    @ObservationIgnored weak var smc: SMCService?
    @ObservationIgnored private var reassertTimer: Timer?

    /// Revert to the system's automatic control above this SoC temperature, no matter the setting.
    private let safetyTempLimit: Double = 92

    private static let installDir = "/Library/Application Support/Islet"
    private static let installedPath = installDir + "/IsletFanHelper"
    private var bundledPath: String { Bundle.main.bundlePath + "/Contents/Helpers/IsletFanHelper" }

    init() { refreshInstalled() }

    func isManual(_ fan: Int) -> Bool { manual[fan] != nil }
    func target(_ fan: Int) -> Int? { manual[fan] }

    func refreshInstalled() { isHelperInstalled = Self.checkInstalled() }

    static func checkInstalled() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: installedPath) else { return false }
        let owner = (attrs[.ownerAccountID] as? NSNumber)?.intValue ?? -1
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        return owner == 0 && (perms & 0o4000) != 0   // root-owned + setuid bit
    }

    /// One admin prompt installs the helper setuid-root. Returns true on success.
    @discardableResult
    func install() -> Bool {
        guard FileManager.default.fileExists(atPath: bundledPath) else {
            lastMessage = "Fan helper is missing from the app bundle."
            return false
        }
        // The bundle can sit anywhere, so its path is untrusted input to a root shell.
        let quotedSource = "'" + bundledPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let shell = "mkdir -p '\(Self.installDir)' && cp \(quotedSource) '\(Self.installedPath)' "
            + "&& chown root:wheel '\(Self.installedPath)' && chmod 4755 '\(Self.installedPath)'"
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            lastMessage = (error["NSAppleScriptErrorMessage"] as? String) ?? "Install failed."
        }
        refreshInstalled()
        if isHelperInstalled { lastMessage = "Fan control enabled." }
        return isHelperInstalled
    }

    func setManual(fan: Int, rpm: Int) {
        guard isHelperInstalled else { lastMessage = "Enable fan control first."; return }
        manual[fan] = rpm
        run(["set", String(fan), String(rpm)])
        startWatchdog()
    }

    func setAuto(fan: Int) {
        manual[fan] = nil
        run(["auto", String(fan)])
        if manual.isEmpty { stopWatchdog() }
    }

    func setAllAuto() {
        manual.removeAll()
        run(["autoall", "4"])
        stopWatchdog()
    }

    /// Returns fans to the system before the app exits.
    func revertOnQuit() {
        guard isHelperInstalled, !manual.isEmpty else { return }
        run(["autoall", "4"])
    }

    // MARK: - Helper invocation

    @discardableResult
    private func run(_ args: [String]) -> Bool {
        guard isHelperInstalled else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.installedPath)
        process.arguments = args
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                IsletLog.write("hud", "fan helper \(args) exited \(process.terminationStatus)")
            }
            return process.terminationStatus == 0
        } catch {
            lastMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Watchdog

    private func startWatchdog() {
        guard reassertTimer == nil else { return }
        reassertTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
    }

    private func stopWatchdog() {
        reassertTimer?.invalidate()
        reassertTimer = nil
    }

    private func watchdogTick() {
        guard !manual.isEmpty else { stopWatchdog(); return }
        let temp = max(smc?.cpuTemp ?? 0, smc?.gpuTemp ?? 0)
        if temp >= safetyTempLimit {
            lastMessage = "Too hot (\(Int(temp))°C) — fans returned to automatic."
            IsletLog.write("hud", "fan safety trip at \(Int(temp))°C; reverting to auto")
            setAllAuto()
            return
        }
        // Re-assert in case the system thermal manager reclaimed a fan.
        for (fan, rpm) in manual { run(["set", String(fan), String(rpm)]) }
    }
}
