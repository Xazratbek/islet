import Foundation
import SQLite3

struct RawNotification {
    let recordID: Int64
    let bundleID: String
    let title: String
    let subtitle: String
    let body: String
    let category: String
    let date: Date
}

/// Source of other apps' notifications. macOS has no public API for this, so every
/// private-format detail lives behind this protocol.
protocol NotificationMirrorProvider: AnyObject {
    /// Called on a background queue.
    var onNotifications: (@Sendable ([RawNotification]) -> Void)? { get set }
    /// Returns false when the source can't be read (usually missing Full Disk Access).
    func start() -> Bool
    func stop()
    func recordExists(_ recordID: Int64) -> Bool
}

/// Tails usernoted's SQLite database (~/Library/Group Containers/group.com.apple.usernoted/db2/db).
/// Each `record.data` blob is a binary plist: { app, date, req: { titl, subt, body, cate, … } }.
final class UsernotedDatabaseProvider: NotificationMirrorProvider, @unchecked Sendable {
    static let databaseURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")

    var onNotifications: (@Sendable ([RawNotification]) -> Void)?

    /// Apps whose notifications aren't written to the `record` table are detected from the
    /// `delivered` table instead — arrival only, without text. WhatsApp *does* write full
    /// records (title + body), so it is NOT here; it goes through the normal content path.
    static let genericBundleIDs: Set<String> = []

    private let queue = DispatchQueue(label: "uz.xazratbek.Islet.notifications")
    private var db: OpaquePointer?
    /// rec_id → content hash of the most recent records. A plain high-water mark on rec_id misses
    /// messages that an app coalesces by *updating one notification in place* (Telegram groups a
    /// chat's messages into a single record it rewrites), so instead we re-scan the recent window
    /// and surface any record whose content is new or changed.
    private var seen: [Int64: Int] = [:]
    private var seeded = false
    private var deliveredUUIDs: [Int64: Set<Data>] = [:]
    private var walSource: DispatchSourceFileSystemObject?
    private var pollTimer: DispatchSourceTimer?
    private var pendingRead = false

    func start() -> Bool {
        queue.sync {
            guard db == nil else { return true }
            guard openDatabase(), maxRecordID() != nil else {
                closeDatabase()
                return false
            }
            IsletLog.write("notif", "DB opened; seeding recent records and watching for new/updated ones")
            seedDelivered()
            readNewRecords()   // seeds `seen` without emitting (seeded flips to true)
            watchWAL()
            startPolling()
            return true
        }
    }

    func stop() {
        queue.sync {
            walSource?.cancel()
            walSource = nil
            pollTimer?.cancel()
            pollTimer = nil
            closeDatabase()
        }
    }

    func recordExists(_ recordID: Int64) -> Bool {
        queue.sync {
            guard let db else { return false }
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, "SELECT 1 FROM record WHERE rec_id = ?", -1, &statement, nil) == SQLITE_OK else { return false }
            sqlite3_bind_int64(statement, 1, recordID)
            return sqlite3_step(statement) == SQLITE_ROW
        }
    }

    // MARK: - Database

    private func openDatabase() -> Bool {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(Self.databaseURL.path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return false
        }
        sqlite3_busy_timeout(handle, 500)
        db = handle
        return true
    }

    private func closeDatabase() {
        if let db { sqlite3_close(db) }
        db = nil
    }

    private func maxRecordID() -> Int64? {
        guard let db else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(rec_id), 0) FROM record", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func readNewRecords() {
        pendingRead = false
        guard let db else { return }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // Re-scan the most recent records (not just rec_id > high-water): a coalesced record keeps
        // its rec_id but gets a new body for each new message, so a high-water query would deliver
        // only the first message in a chat and silently drop the rest.
        let sql = "SELECT rec_id, data FROM record ORDER BY rec_id DESC LIMIT 60"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }

        var results: [RawNotification] = []
        var present = Set<Int64>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let recordID = sqlite3_column_int64(statement, 0)
            present.insert(recordID)
            guard let bytes = sqlite3_column_blob(statement, 1) else { continue }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 1)))
            guard let notification = Self.parse(data, recordID: recordID) else {
                if seen[recordID] == nil { IsletLog.write("notif", "record #\(recordID) unparseable (\(data.count) bytes)") }
                continue
            }
            let hash = Self.contentHash(notification)
            defer { seen[recordID] = hash }
            guard seeded, seen[recordID] != hash else { continue }
            IsletLog.write("notif", "record #\(recordID) app=\(notification.bundleID) title.len=\(notification.title.count) body.len=\(notification.body.count)\(seen[recordID] == nil ? "" : " (updated)")")
            results.append(notification)
        }
        // Keep the map bounded to records still in the recent window.
        seen = seen.filter { present.contains($0.key) }
        if !seeded {
            seeded = true
            IsletLog.write("notif", "seeded \(seen.count) existing records")
        }
        results.append(contentsOf: readDeliveredOnly())
        if !results.isEmpty { onNotifications?(results.sorted { $0.recordID < $1.recordID }) }
    }

    private static func contentHash(_ n: RawNotification) -> Int {
        var hasher = Hasher()
        hasher.combine(n.title)
        hasher.combine(n.subtitle)
        hasher.combine(n.body)
        hasher.combine(n.date)
        return hasher.finalize()
    }

    // MARK: - Delivered-table apps (WhatsApp etc.)

    /// Reads the current delivered-notification UUID list for the generic apps and emits a
    /// content-less notification for each UUID that wasn't there before.
    private func readDeliveredOnly() -> [RawNotification] {
        guard let db, !Self.genericBundleIDs.isEmpty else { return [] }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT d.app_id, a.identifier, d.list FROM delivered d JOIN app a ON a.app_id = d.app_id"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }

        var results: [RawNotification] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let appID = sqlite3_column_int64(statement, 0)
            guard let idBytes = sqlite3_column_text(statement, 1) else { continue }
            let identifier = String(cString: idBytes)
            guard Self.genericBundleIDs.contains(identifier.lowercased()) else { continue }
            let uuids = Self.uuids(sqlite3_column_blob(statement, 2), count: Int(sqlite3_column_bytes(statement, 2)))
            let previous = deliveredUUIDs[appID] ?? []
            deliveredUUIDs[appID] = uuids
            for uuid in uuids.subtracting(previous) {
                // Stable, always-negative id so it never collides with real (positive) record ids.
                let magnitude = UInt64(bitPattern: Int64(truncatingIfNeeded: uuid.hashValue)) % 1_000_000_000
                results.append(RawNotification(
                    recordID: -Int64(magnitude) - 1,
                    bundleID: identifier,
                    title: "",
                    subtitle: "",
                    body: "New message",
                    category: "",
                    date: Date()
                ))
            }
        }
        return results
    }

    /// Record the current delivered UUIDs at startup so existing notifications aren't re-announced.
    private func seedDelivered() {
        _ = readDeliveredOnly()
    }

    /// Splits a delivered BLOB (concatenated 16-byte UUIDs) into a set.
    private static func uuids(_ bytes: UnsafeRawPointer?, count: Int) -> Set<Data> {
        guard let bytes, count >= 16 else { return [] }
        let data = Data(bytes: bytes, count: count)
        var result = Set<Data>()
        var offset = 0
        while offset + 16 <= count {
            result.insert(data.subdata(in: offset..<offset + 16))
            offset += 16
        }
        return result
    }

    private static func parse(_ data: Data, recordID: Int64) -> RawNotification? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let app = plist["app"] as? String else { return nil }
        let request = plist["req"] as? [String: Any] ?? [:]
        let date: Date
        if let value = plist["date"] as? Double {
            date = Date(timeIntervalSinceReferenceDate: value)
        } else {
            date = plist["date"] as? Date ?? Date()
        }
        return RawNotification(
            recordID: recordID,
            bundleID: app,
            title: request["titl"] as? String ?? "",
            subtitle: request["subt"] as? String ?? "",
            body: request["body"] as? String ?? "",
            category: request["cate"] as? String ?? "",
            date: date
        )
    }

    // MARK: - Change detection

    private func scheduleRead() {
        guard !pendingRead else { return }
        pendingRead = true
        queue.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.readNewRecords() }
    }

    private func watchWAL() {
        walSource?.cancel()
        let walPath = Self.databaseURL.path + "-wal"
        let fd = open(walPath, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue
        )
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            if source.data.contains(.delete) || source.data.contains(.rename) {
                self.queue.asyncAfter(deadline: .now() + 0.5) { self.watchWAL() }
            }
            self.scheduleRead()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        walSource = source
    }

    private func startPolling() {
        // Fast poll so a message reaches the island almost as soon as macOS delivers it
        // (the WAL file-event can lag a second or two). The queries are tiny and indexed.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.35, repeating: 0.35)
        timer.setEventHandler { [weak self] in self?.readNewRecords() }
        timer.resume()
        pollTimer = timer
    }
}
