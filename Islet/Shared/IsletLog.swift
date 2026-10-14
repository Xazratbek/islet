import Foundation

/// Lightweight rotating file logger for diagnosing features that only misbehave with real events
/// (calls, HUD keys). Writes to ~/Library/Application Support/Islet/<name>.log. Thread-safe.
enum IsletLog {
    private static let lock = NSLock()
    private static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Islet", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static func write(_ category: String, _ message: @autoclosure () -> String) {
        // On by default while calls/HUD are being stabilised; a Settings toggle can turn it off.
        let enabled = UserDefaults.standard.object(forKey: "diagnosticsLogging") as? Bool ?? true
        guard enabled else { return }
        let line = Self.stamp() + " " + message() + "\n"
        let url = folder.appendingPathComponent("\(category).log")
        lock.lock()
        defer { lock.unlock() }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           (attributes[.size] as? Int ?? 0) > 300_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}
