import Foundation
import CryptoKit
import GRDB

/// One version of a note: its text from `time` until the next version's.
public struct NoteVersion: Identifiable, Hashable {
    public enum Author: String {
        /// The text from before the first change that was kept.
        case earlier
        case hanji
        /// Another app: an AI tool, a sync, a script.
        case others
        /// Found when the vault was opened.
        case whileClosed
        /// An earlier version, put back by the user.
        case restored
    }
    public enum Kind: String { case changed, created, deleted }
    public let id: Int64
    /// Vault-relative.
    public let path: String
    public let time: Date
    public let author: Author
    public let kind: Kind
}

/// What the notes of a vault said before: a version for every change by another
/// app, and one for every ten minutes of the user's own. Kept outside the vault,
/// so it neither syncs nor wakes the watcher, for 90 days and within a size
/// limit. Any thread may use it.
public final class NoteHistory {
    private let dbQueue: DatabaseQueue
    private let now: () -> Date
    private var recorded = 0
    private let lock = NSLock()

    public static let keptFor: TimeInterval = 90 * 86_400
    public static let maxBytes = 200_000_000
    /// Larger files aren't notes someone wrote.
    static let maxNoteBytes = 2_000_000

    /// `~/Library/Application Support/hanji/history`
    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hanji/history")
    }

    /// The history of the vault at `root`, kept in `folder`.
    public convenience init(vaultRoot root: URL, in folder: URL) throws {
        let hex = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        try self.init(file: folder.appendingPathComponent("\(hex).db"))
    }

    public init(file: URL, now: @escaping () -> Date = Date.init) throws {
        self.now = now
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        dbQueue = try DatabaseQueue(path: file.path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "version") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("path", .text).notNull()
                t.column("started", .double).notNull()   // the first change that went into it
                t.column("time", .double).notNull()      // the last one
                t.column("author", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("text", .blob)                  // zlib; null when the note was deleted
                t.column("size", .integer).notNull()
            }
            try db.create(indexOn: "version", columns: ["path"])
        }
        try migrator.migrate(dbQueue)
    }

    // MARK: - Keeping

    /// The note at `path` went from `before` (nil: it wasn't there) to `after`
    /// (nil: it's gone). `before` is only kept when there's no version of it yet.
    public func record(_ path: String, before: String?, after: String?, by author: NoteVersion.Author) {
        guard (after?.utf8.count ?? 0) <= Self.maxNoteBytes, (before?.utf8.count ?? 0) <= Self.maxNoteBytes else { return }
        let time = now().timeIntervalSince1970
        try? dbQueue.write { db in
            let last = try Row.fetchOne(db, sql: "SELECT * FROM version WHERE path = ? ORDER BY id DESC LIMIT 1", arguments: [path])
            let lastKind = last.flatMap { NoteVersion.Kind(rawValue: $0["kind"]) }
            if lastKind == nil || lastKind == .deleted, let before, !before.isEmpty {
                try Self.insert(path, before, .earlier, .changed, time, in: db)
            } else if let last, lastKind != .deleted {
                if let after, Self.text(in: last) == after { return }
                // Typing on, or a tool's next edit: the same version.
                let grows: TimeInterval = author == .hanji ? 600 : author == .others ? 60 : 0
                if let after, last["author"] == author.rawValue, time - (last["started"] as Double) < grows {
                    let blob = Self.packed(after)
                    try db.execute(sql: "UPDATE version SET text = ?, size = ?, time = ? WHERE id = ?",
                                   arguments: [blob, blob.count, time, last["id"] as Int64])
                    return
                }
            }
            try Self.insert(path, after, author, after == nil ? .deleted : before == nil && last == nil ? .created : .changed, time, in: db)
        }
        lock.lock()
        recorded += 1
        let due = recorded % 200 == 0
        lock.unlock()
        if due { prune() }
    }

    private static func insert(_ path: String, _ text: String?, _ author: NoteVersion.Author, _ kind: NoteVersion.Kind,
                               _ time: Double, in db: Database) throws {
        let blob = text.map(packed)
        try db.execute(sql: "INSERT INTO version (path, started, time, author, kind, text, size) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       arguments: [path, time, time, author.rawValue, kind.rawValue, blob, blob?.count ?? 0])
    }

    private static func packed(_ text: String) -> Data {
        let data = Data(text.utf8)
        return data.isEmpty ? data : (try? (data as NSData).compressed(using: .zlib) as Data) ?? data
    }

    private static func text(in row: Row) -> String? {
        guard let data: Data = row["text"] else { return nil }
        return String(decoding: (try? (data as NSData).decompressed(using: .zlib) as Data) ?? data, as: UTF8.self)
    }

    /// A note or a folder was renamed or moved: its versions go along.
    public func move(from old: String, to new: String) {
        try? dbQueue.write { db in
            try db.execute(sql: "UPDATE version SET path = ? WHERE path = ?", arguments: [new, old])
            try db.execute(sql: "UPDATE version SET path = ? || substr(path, length(?) + 1) WHERE substr(path, 1, length(?) + 1) = ? || '/'",
                           arguments: [new, old, old, old])
        }
    }

    /// Drop the versions older than 90 days, and the oldest ones over the limit.
    public func prune(maxBytes: Int = NoteHistory.maxBytes) {
        try? dbQueue.write { db in
            try db.execute(sql: "DELETE FROM version WHERE time < ?", arguments: [now().timeIntervalSince1970 - Self.keptFor])
            try db.execute(sql: """
                DELETE FROM version WHERE id IN (
                  SELECT id FROM (SELECT id, SUM(size) OVER (ORDER BY id DESC) AS total FROM version) WHERE total > ?)
                """, arguments: [maxBytes])
        }
    }

    // MARK: - Looking

    /// A note's versions, newest first.
    public func versions(of path: String) throws -> [NoteVersion] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, path, time, author, kind FROM version WHERE path = ? ORDER BY id DESC",
                             arguments: [path]).compactMap(Self.version)
        }
    }

    /// What other apps changed in the whole vault, newest first.
    public func changesByOthers(limit: Int = 200) throws -> [NoteVersion] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, path, time, author, kind FROM version WHERE author IN ('others', 'whileClosed') ORDER BY id DESC LIMIT ?
                """, arguments: [limit]).compactMap(Self.version)
        }
    }

    /// The version of the same note before this one.
    public func previous(to version: NoteVersion) throws -> NoteVersion? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT id, path, time, author, kind FROM version WHERE path = ? AND id < ? ORDER BY id DESC LIMIT 1",
                             arguments: [version.path, version.id]).flatMap(Self.version)
        }
    }

    /// The version's text; nil when the note was deleted.
    public func text(of version: NoteVersion) throws -> String? {
        try dbQueue.read { db in
            try Row.fetchOne(db, sql: "SELECT text FROM version WHERE id = ?", arguments: [version.id]).flatMap(Self.text)
        }
    }

    private static func version(_ row: Row) -> NoteVersion? {
        guard let author = NoteVersion.Author(rawValue: row["author"]), let kind = NoteVersion.Kind(rawValue: row["kind"]) else { return nil }
        return NoteVersion(id: row["id"], path: row["path"], time: Date(timeIntervalSince1970: row["time"]), author: author, kind: kind)
    }
}
