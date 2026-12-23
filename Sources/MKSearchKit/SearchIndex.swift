import Foundation
import CryptoKit
import GRDB
import MarkdownCore

/// A note found changed: its text as last indexed (nil: it wasn't there) and as
/// it is on disk now (nil: it's gone).
public struct NoteChange {
    public let path: String
    public let before: String?
    public let after: String?
}

/// Persistent per-vault full-text index (SQLite + FTS5 trigram via GRDB).
/// Lives in Application Support — outside the vault, so index writes never
/// pollute the vault or wake the vault's FSEvents watcher.
public final class SearchIndex {
    private let dbQueue: DatabaseQueue
    /// Serializes whole-vault reindex passes: a background pass (AppState's
    /// reindex queue) and a direct call must not interleave their mtime-skip
    /// reads/writes, or a just-saved note can be left unindexed.
    private let reindexLock = NSLock()
    /// Called for each note `reindexAll` finds changed — not for those of a vault
    /// it hasn't seen. On the caller's queue. (Text is indexed precomposed, so
    /// `before` is too.)
    public var onNoteChange: ((NoteChange) -> Void)?

    public convenience init(vaultRoot: URL) throws { try self.init(file: Self.indexFileURL(forVault: vaultRoot)) }

    public init(file url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)          // two command-line tools at once
        configuration.prepareDatabase { $0.add(function: Self.pathContains) }
        dbQueue = try DatabaseQueue(path: url.path, configuration: configuration)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "note") { t in
                t.column("path", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("mtime", .double).notNull()
            }
            try db.execute(sql: """
                CREATE VIRTUAL TABLE note_fts USING fts5(
                  path UNINDEXED, title, body, tokenize='trigram'
                )
                """)
        }
        // ⚠️ Never edit an applied migration's body — GRDB tracks identifiers
        // only and silently skips re-runs. Repairs go in a NEW migration.
        migrator.registerMigration("v2") { db in
            try db.create(table: "link") { t in
                t.column("source", .text).notNull()    // vault-relative path of the linking note
                t.column("target", .text).notNull()    // normalized: lowercased, .md stripped
                t.column("offset", .integer).notNull() // UTF-16 offset of the link in source body
            }
            try db.create(indexOn: "link", columns: ["target"])
            // Force a full re-derive on the next reindex pass: links are
            // extracted during upsert, and mtime-skip would otherwise leave
            // pre-v2 rows without link data forever.
            try db.execute(sql: "DELETE FROM note")
            try db.execute(sql: "DELETE FROM note_fts")
        }
        migrator.registerMigration("v3") { db in
            try db.create(table: "tag") { t in
                t.column("path", .text).notNull()
                t.column("tag", .text).notNull()      // lowercased, no '#'
            }
            try db.create(table: "field") { t in
                t.column("path", .text).notNull()
                t.column("key", .text).notNull()      // lowercased
                t.column("value", .text).notNull()
            }
            try db.create(indexOn: "tag", columns: ["tag"])
            try db.create(indexOn: "field", columns: ["key"])
            // Backfill: force re-derive (mtime-skip would starve the new tables).
            try db.execute(sql: "DELETE FROM note")
            try db.execute(sql: "DELETE FROM note_fts")
        }
        migrator.registerMigration("v4") { db in
            // Re-derive everything: text is now stored NFC (so decomposed Korean
            // is searchable), and tags/links are no longer taken from code.
            for table in ["note", "note_fts", "link", "tag", "field"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
        }
        migrator.registerMigration("v5") { db in
            // Every note's old rows are deleted before its new ones go in, so each
            // table has to find them without reading the rest of the vault's. FTS5
            // can only look a row up by rowid: `note` keeps it.
            try db.create(indexOn: "link", columns: ["source"])
            try db.create(indexOn: "tag", columns: ["path"])
            try db.create(indexOn: "field", columns: ["path"])
            try db.alter(table: "note") { t in t.add(column: "ftsRowid", .integer) }
            // From the rows already here: re-deriving them would read every note.
            try db.execute(sql: """
                CREATE TEMP TABLE fts_row (path TEXT PRIMARY KEY, id INTEGER NOT NULL);
                INSERT OR REPLACE INTO fts_row SELECT path, rowid FROM note_fts;
                UPDATE note SET ftsRowid = (SELECT id FROM fts_row WHERE fts_row.path = note.path);
                DROP TABLE fts_row;
                """)
        }
        try migrator.migrate(dbQueue)
    }

    /// `~/Library/Application Support/hanji/index/<sha256-of-vault-path>.db`
    public static func indexFileURL(forVault root: URL) -> URL {
        let canonical = root.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        return support.appendingPathComponent("hanji/index/\(hex).db")
    }

    // MARK: - Indexing

    /// Index every `.md` under the vault, skipping files whose mtime is
    /// unchanged. Returns the number of files (re)indexed.
    @discardableResult
    public func reindexAll(vault root: URL) throws -> Int {
        reindexLock.lock()
        defer { reindexLock.unlock() }
        let fm = FileManager.default
        var seen: Set<String> = []
        var changed = 0
        // One read up front instead of a DB roundtrip per file.
        let storedMtimes: [String: Double] = try dbQueue.read { db in
            var out: [String: Double] = [:]
            // A row without `ftsRowid` was written by an earlier version of the
            // app, run again on this index: index its note afresh.
            for row in try Row.fetchAll(db, sql: "SELECT path, mtime FROM note WHERE ftsRowid IS NOT NULL") {
                out[row["path"]] = row["mtime"]
            }
            return out
        }
        if let en = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                  options: [.skipsHiddenFiles]) {
            for case let url as URL in en where url.pathExtension.lowercased() == "md" {
                let path = relativePath(of: url, under: root)
                seen.insert(path)
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate?.timeIntervalSince1970 ?? 0
                if let stored = storedMtimes[path], abs(stored - mtime) < 0.001 { continue }
                let tell = storedMtimes.isEmpty ? nil : onNoteChange
                let before = tell == nil ? nil : try body(of: path)
                let after = try upsert(path: path, url: url, mtime: mtime)
                if let tell, let after { tell(NoteChange(path: path, before: before, after: after)) }
                changed += 1
            }
        }
        // Drop rows for files that no longer exist.
        let indexed = try dbQueue.read { db in
            try String.fetchAll(db, sql: "SELECT path FROM note")
        }
        let gone = indexed.filter { !seen.contains($0) }
        let lost = onNoteChange == nil ? [] : try gone.map { NoteChange(path: $0, before: try body(of: $0), after: nil) }
        if !gone.isEmpty { try remove(paths: gone) }
        lost.forEach { onNoteChange?($0) }
        return changed
    }

    /// Incrementally (re)index specific vault-relative paths; missing files are removed.
    public func reindex(paths: [String], vault root: URL) throws {
        for path in paths {
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path) else {
                try remove(paths: [path])
                continue
            }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate?.timeIntervalSince1970 ?? 0
            try upsert(path: path, url: url, mtime: mtime)
        }
    }

    public func remove(paths: [String]) throws {
        try dbQueue.write { db in
            for path in paths {
                try Self.deleteText(of: path, in: db)
                try db.execute(sql: "DELETE FROM note WHERE path = ?", arguments: [path])
                try db.execute(sql: "DELETE FROM link WHERE source = ?", arguments: [path])
                try db.execute(sql: "DELETE FROM tag WHERE path = ?", arguments: [path])
                try db.execute(sql: "DELETE FROM field WHERE path = ?", arguments: [path])
            }
        }
    }

    /// A note's text as indexed: precomposed, and as of the last pass.
    public func body(of path: String) throws -> String? {
        try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT body FROM note_fts WHERE rowid = (SELECT ftsRowid FROM note WHERE path = ?)",
                                arguments: [path])
        }
    }

    public func indexedCount() throws -> Int {
        try dbQueue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note") ?? 0
        }
    }

    /// Returns the note's text; nil when it can't be read.
    @discardableResult
    private func upsert(path: String, url: URL, mtime: Double) throws -> String? {
        // Everything searchable is stored precomposed (NFC): Finder and many sync
        // tools write decomposed (NFD) Korean, which wouldn't match what's typed.
        // `path` stays as it is on disk — it's how the file is found again.
        let text = try? String(contentsOf: url, encoding: .utf8)
        let body = (text ?? "").precomposedStringWithCanonicalMapping
        let title = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        try dbQueue.write { db in
            try Self.deleteText(of: path, in: db)
            try db.execute(sql: "INSERT INTO note_fts (path, title, body) VALUES (?, ?, ?)",
                           arguments: [path, title, body])
            try db.execute(sql: "INSERT OR REPLACE INTO note (path, title, mtime, ftsRowid) VALUES (?, ?, ?, ?)",
                           arguments: [path, title, mtime, db.lastInsertedRowID])
            try db.execute(sql: "DELETE FROM link WHERE source = ?", arguments: [path])
            for ref in LinkParser.links(in: body) {
                try db.execute(sql: "INSERT INTO link (source, target, offset) VALUES (?, ?, ?)",
                               arguments: [path, Self.normalizeTarget(ref.target), ref.range.lowerBound])
            }
            try db.execute(sql: "DELETE FROM tag WHERE path = ?", arguments: [path])
            try db.execute(sql: "DELETE FROM field WHERE path = ?", arguments: [path])
            for tag in Tags.extract(from: body) {
                try db.execute(sql: "INSERT INTO tag (path, tag) VALUES (?, ?)",
                               arguments: [path, tag.lowercased()])
            }
            for (key, value) in Frontmatter.parse(body) {
                try db.execute(sql: "INSERT INTO field (path, key, value) VALUES (?, ?, ?)",
                               arguments: [path, key, value])
            }
        }
        return text
    }

    /// Delete a note's `note_fts` row, before its `note` row changes. By rowid:
    /// by path, FTS5 reads every note's row.
    private static func deleteText(of path: String, in db: Database) throws {
        guard let note = try Row.fetchOne(db, sql: "SELECT ftsRowid FROM note WHERE path = ?",
                                          arguments: [path]) else { return }
        if let id: Int64 = note["ftsRowid"] {
            try db.execute(sql: "DELETE FROM note_fts WHERE rowid = ?", arguments: [id])
        } else {
            try db.execute(sql: "DELETE FROM note_fts WHERE path = ?", arguments: [path])
        }
    }

    private func relativePath(of url: URL, under root: URL) -> String {
        let r = root.standardizedFileURL.path + "/"
        let u = url.standardizedFileURL.path
        return u.hasPrefix(r) ? String(u.dropFirst(r.count)) : url.lastPathComponent
    }

    // MARK: - Search

    public func search(_ typed: String, limit: Int = 50) throws -> [SearchHit] {
        try results(for: SearchQuery(typed), limit: limit).hits
    }

    /// The notes that have everything `query` asks for: those with its words in
    /// a row as typed first, then the best match (the title counting for more).
    /// Text of 3+ characters is found with the trigram index; FTS5 can't MATCH
    /// anything shorter, so 1–2 characters — most Korean words — take a LIKE scan.
    public func results(for query: SearchQuery, limit: Int = 50) throws -> SearchResults {
        guard !query.isEmpty else { return .none }
        var match: [String] = [], short: [String] = []
        var conditions: [String] = [], arguments: StatementArguments = []
        func tagCondition(_ tag: String) -> String {
            arguments += [tag, Self.likeEscaped(tag) + "/%"]
            return "path IN (SELECT path FROM tag WHERE tag = ? OR tag LIKE ? ESCAPE '\\')"
        }
        func pathCondition(_ part: String) -> String {
            arguments += [part.lowercased()]
            return "path_contains(path, ?)"
        }
        let like = "(title LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\')"
        func pattern(_ text: String) -> String { "%" + Self.likeEscaped(text) + "%" }

        for text in query.texts {
            if text.count >= 3 { match.append(Self.ftsString(text)) } else { short.append(text) }
        }
        if !match.isEmpty {
            conditions.append("note_fts MATCH ?")
            arguments += [match.joined(separator: " AND ")]
        }
        for text in short {
            conditions.append(like)
            arguments += [pattern(text), pattern(text)]
        }
        // Words are looked for in note_fts; tags and folders alone need no text,
        // and `note` lists the notes without going near it.
        let (table, id) = query.texts.isEmpty ? ("note", "ftsRowid") : ("note_fts", "rowid")
        for term in query.include {
            switch term {
            case .text: break
            case .tag(let tag): conditions.append(tagCondition(tag))
            case .path(let part): conditions.append(pathCondition(part))
            }
        }
        for term in query.exclude {
            switch term {
            case .text(let text) where text.count >= 3:
                conditions.append("\(id) NOT IN (SELECT rowid FROM note_fts WHERE note_fts MATCH ?)")
                arguments += [Self.ftsString(text)]
            case .text(let text):
                conditions.append("\(id) NOT IN (SELECT rowid FROM note_fts WHERE \(like))")
                arguments += [pattern(text), pattern(text)]
            case .tag(let tag): conditions.append("NOT " + tagCondition(tag))
            case .path(let part): conditions.append("NOT " + pathCondition(part))
            }
        }
        var order: [String] = []
        if let phrase = query.phrase, phrase.count >= 3 {
            order.append("rowid IN (SELECT rowid FROM note_fts WHERE note_fts MATCH ?) DESC")
            arguments += [Self.ftsString(phrase)]
        }
        if !match.isEmpty {
            order.append("bm25(note_fts, 0, 10, 1)")
        } else if !short.isEmpty {
            order.append(short.map { _ in "(title LIKE ? ESCAPE '\\')" }.joined(separator: " + ") + " DESC")
            arguments += StatementArguments(short.map(pattern))
        }
        // Ties go by path, except where that means reading every note MATCH found.
        order += query.texts.isEmpty ? ["title COLLATE NOCASE", "path"] : [match.isEmpty ? "path" : "rowid"]

        // The ids first, and the text of only the notes shown: sorting the notes
        // themselves would read every one that matches.
        let (rows, total): ([Row], Int) = try dbQueue.read { db in
            let ids = try Int64.fetchAll(db, sql: """
                SELECT \(id) FROM \(table) WHERE \(id) IS NOT NULL AND \(conditions.joined(separator: " AND "))
                ORDER BY \(order.joined(separator: ", "))
                """, arguments: arguments)
            let one = try db.makeStatement(sql: "SELECT path, title, body FROM note_fts WHERE rowid = ?")
            return (try ids.prefix(limit).compactMap { try Row.fetchOne(one, arguments: [$0]) }, ids.count)
        }
        let looked = query.include.compactMap { term -> String? in
            switch term {
            case .text(let text): text
            case .tag(let tag): "#" + tag
            case .path: nil
            }
        }
        return SearchResults(hits: rows.map { SearchHit.make(path: $0["path"], title: $0["title"], body: $0["body"], looked: looked) },
                             total: total)
    }

    /// `text` as one FTS5 string, none of it syntax.
    private static func ftsString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// `path_contains(path, part)`, `part` lowercased. Paths are kept as they are
    /// on disk — Korean often decomposed — and LIKE only ignores the case of ASCII.
    private static let pathContains = DatabaseFunction("path_contains", argumentCount: 2, pure: true) { values in
        guard let path = String.fromDatabaseValue(values[0]), let part = String.fromDatabaseValue(values[1]) else { return false }
        return path.precomposedStringWithCanonicalMapping.lowercased().contains(part)
    }

    /// Paths of the notes whose text holds `text` (ignoring case) — candidates
    /// for an exact search of the files. 3+ characters use the trigram index;
    /// shorter ones a LIKE scan, as `search` does.
    public func notes(containing text: String, limit: Int) throws -> [String] {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !q.isEmpty else { return [] }
        return try dbQueue.read { db in
            if q.count >= 3 {
                return try String.fetchAll(db, sql: "SELECT path FROM note_fts WHERE body MATCH ? LIMIT ?",
                                           arguments: [Self.ftsString(q), limit])
            }
            return try String.fetchAll(db, sql: "SELECT path FROM note_fts WHERE body LIKE ? ESCAPE '\\' LIMIT ?",
                                       arguments: ["%" + Self.likeEscaped(q) + "%", limit])
        }
    }

    /// `s` with LIKE's wildcards and the escape character escaped (ESCAPE '\\').
    static func likeEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - Backlinks

    /// Notes whose links resolve to the note at `relativePath` (filename base
    /// or full relative path, Obsidian-style), one entry per source, with a
    /// context snippet around the first link.
    public func backlinks(of relativePath: String) throws -> [Backlink] {
        let url = URL(fileURLWithPath: "/" + relativePath)   // path math only
        let base = Self.normalizeTarget(url.deletingPathExtension().lastPathComponent)
        let full = Self.normalizeTarget(relativePath)
        let targets = base == full ? [base] : [base, full]
        let placeholders = targets.map { _ in "?" }.joined(separator: ", ")
        struct Row0 { let source: String; let title: String; let body: String; let offset: Int }
        let rows: [Row0] = try dbQueue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT l.source AS source, n.title AS title, f.body AS body, MIN(l.offset) AS offset
                FROM link l
                JOIN note n ON n.path = l.source
                JOIN note_fts f ON f.rowid = n.ftsRowid
                WHERE l.target IN (\(placeholders))
                GROUP BY l.source
                ORDER BY n.title COLLATE NOCASE
                """, arguments: StatementArguments(targets))
            .map { Row0(source: $0["source"], title: $0["title"], body: $0["body"], offset: $0["offset"]) }
        }
        return rows.map { row in
            let ns = row.body as NSString
            let loc = min(max(0, row.offset), max(0, ns.length - 1))
            let linkRange = NSRange(location: loc, length: 0)
            let (snippet, ranges) = SnippetWindow.make(body: row.body, around: linkRange,
                                                       highlight: [base])
            return Backlink(sourcePath: row.source, sourceTitle: row.title,
                            snippet: snippet, matchRanges: ranges)
        }
    }

    private static func normalizeTarget(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping.lowercased()
        if t.hasSuffix(".md") { t = String(t.dropLast(3)) }
        if t.hasPrefix("./") { t = String(t.dropFirst(2)) }
        return t
    }

    /// Every tag, with the number of notes that have it.
    public func tags() throws -> [(tag: String, notes: Int)] {
        try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT tag, COUNT(DISTINCT path) AS notes FROM tag GROUP BY tag ORDER BY notes DESC, tag").map { ($0["tag"], $0["notes"]) }
        }
    }

    // MARK: - Dataview

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// Execute a parsed dataview query: source filter → WHERE → SORT.
    public func dataview(_ query: DataviewQuery.Parsed) throws -> [DataviewQuery.ResultRow] {
        struct Candidate { let path: String; let title: String; let mtime: Double; var fields: [String: String] }
        var candidates: [Candidate] = try dbQueue.read { db in
            let rows: [Row]
            switch query.source {
            case .tag(let tag):
                // A tag includes the tags nested under it, as in search.
                let t = tag.lowercased()
                rows = try Row.fetchAll(db, sql: """
                    SELECT n.path AS path, n.title AS title, n.mtime AS mtime
                    FROM note n JOIN tag t ON t.path = n.path
                    WHERE t.tag = ? OR t.tag LIKE ? ESCAPE '\\'
                    GROUP BY n.path
                    """, arguments: [t, Self.likeEscaped(t) + "/%"])
            case .folder(let raw):
                let folder = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))   // "p/" is "p"
                let escaped = folder.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "%", with: "\\%")
                    .replacingOccurrences(of: "_", with: "\\_")
                rows = try Row.fetchAll(db, sql: """
                    SELECT path, title, mtime FROM note WHERE path LIKE ? ESCAPE '\\'
                    """, arguments: [escaped + "/%"])
            case .all:
                rows = try Row.fetchAll(db, sql: "SELECT path, title, mtime FROM note")
            }
            return rows.map { Candidate(path: $0["path"], title: $0["title"], mtime: $0["mtime"], fields: [:]) }
        }
        guard !candidates.isEmpty else { return [] }

        // Scope the field read to the candidate paths so a small FROM result
        // doesn't materialize the whole vault's fields.
        let candidatePaths = candidates.map { $0.path }
        let placeholders = candidatePaths.map { _ in "?" }.joined(separator: ",")
        let fieldRows: [(String, String, String)] = try dbQueue.read { db in
            try Row.fetchAll(db, sql: "SELECT path, key, value FROM field WHERE path IN (\(placeholders))",
                             arguments: StatementArguments(candidatePaths))
                .map { ($0["path"], $0["key"], $0["value"]) }
        }
        var fieldMap: [String: [String: String]] = [:]
        for (path, key, value) in fieldRows { fieldMap[path, default: [:]][key] = value }
        for i in candidates.indices { candidates[i].fields = fieldMap[candidates[i].path] ?? [:] }

        func value(_ c: Candidate, _ key: String) -> String? {
            switch key {
            case "file.name": return c.title
            case "file.mtime": return Self.dayFormatter.string(from: Date(timeIntervalSince1970: c.mtime))
            default: return c.fields[key]
            }
        }

        let filtered = candidates.filter { c in
            query.conditions.allSatisfy { cond in
                guard let lhs = value(c, cond.field) else { return false }   // missing field ⇒ false
                if let ln = Double(lhs), let rn = Double(cond.value) {
                    switch cond.op {
                    case .eq: return ln == rn
                    case .ne: return ln != rn
                    case .lt: return ln < rn
                    case .le: return ln <= rn
                    case .gt: return ln > rn
                    case .ge: return ln >= rn
                    }
                }
                let cmp = lhs.caseInsensitiveCompare(cond.value)
                switch cond.op {
                case .eq: return cmp == .orderedSame
                case .ne: return cmp != .orderedSame
                case .lt: return cmp == .orderedAscending
                case .le: return cmp != .orderedDescending
                case .gt: return cmp == .orderedDescending
                case .ge: return cmp != .orderedAscending
                }
            }
        }

        let sortField = query.sort?.field ?? "file.name"
        let ascending = query.sort?.ascending ?? true
        func sortValue(_ c: Candidate) -> (Double?, String) {
            if sortField == "file.mtime" { return (c.mtime, "") }
            let v = value(c, sortField) ?? ""
            return (Double(v), v.lowercased())
        }
        let sorted = filtered.sorted { a, b in
            let av = sortValue(a), bv = sortValue(b)
            let comparison: ComparisonResult
            if let an = av.0, let bn = bv.0 {
                comparison = an == bn ? .orderedSame : (an < bn ? .orderedAscending : .orderedDescending)
            } else if av.1 != bv.1 {
                comparison = av.1 < bv.1 ? .orderedAscending : .orderedDescending
            } else {
                comparison = .orderedSame
            }
            if comparison == .orderedSame {
                return a.title.lowercased() < b.title.lowercased()   // stable tiebreak
            }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }

        return sorted.map { c in
            DataviewQuery.ResultRow(path: c.path, title: c.title,
                                    values: query.columns.map { value(c, $0) })
        }
    }
}

/// One backlink: a note whose body links to the queried note.
public struct Backlink: Identifiable {
    public let sourcePath: String
    public let sourceTitle: String
    public let snippet: String
    public let matchRanges: [Range<Int>]
    public var id: String { sourcePath }
}
