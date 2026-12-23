import Foundation
import Combine
import SQLite3
import AppCore
import MKSearchKit

/// Re-indexing one note costs the same whatever the rest of the vault holds: its
/// old rows are found by an index, not by reading every note's rows.
func indexScaleChecks() {
    let fm = FileManager.default
    func seconds(otherLinks: Int) -> Double {
        let vault = fm.temporaryDirectory.appendingPathComponent("mk-scale-\(UUID().uuidString)")
        try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: vault) }
        try? String(repeating: "[[a]]\n", count: otherLinks)
            .write(to: vault.appendingPathComponent("Hub.md"), atomically: true, encoding: .utf8)
        try? "small".write(to: vault.appendingPathComponent("s.md"), atomically: true, encoding: .utf8)
        guard let index = try? SearchIndex(vaultRoot: vault) else { expect(false, "index opens"); return 0 }
        defer { try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)) }
        _ = try? index.reindexAll(vault: vault)
        let start = Date()
        try? index.reindex(paths: Array(repeating: "s.md", count: 200), vault: vault)
        return Date().timeIntervalSince(start)
    }
    let alone = seconds(otherLinks: 1), among = seconds(otherLinks: 200_000)
    expect(among < alone * 2 + 0.1, "a note's re-index doesn't read other notes' links (\(alone) s → \(among) s)")
}

/// An index written by an earlier version keeps its rows — the notes aren't read
/// again — and each note still has one entry once it is edited or removed.
func indexMigrationChecks() {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-mig-\(UUID().uuidString)")
    try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: vault) }
    let dbURL = SearchIndex.indexFileURL(forVault: vault)
    try? fm.createDirectory(at: dbURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dbURL) }
    for name in ["a", "b"] {
        try? "disk text \(name)".write(to: vault.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
    }
    func mtime(_ name: String) -> Double {
        let url = URL(fileURLWithPath: vault.appendingPathComponent(name).path)
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
    }
    // Rows go into note_fts the other way round from note, so nothing can pass by
    // taking one table's rowid for the other's.
    run(sql: """
        CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
        INSERT INTO grdb_migrations VALUES ('v1'), ('v2'), ('v3'), ('v4');
        CREATE TABLE note (path TEXT PRIMARY KEY, title TEXT NOT NULL, mtime DOUBLE NOT NULL);
        CREATE VIRTUAL TABLE note_fts USING fts5(path UNINDEXED, title, body, tokenize='trigram');
        CREATE TABLE link (source TEXT NOT NULL, target TEXT NOT NULL, offset INTEGER NOT NULL);
        CREATE INDEX link_on_target ON link(target);
        CREATE TABLE tag (path TEXT NOT NULL, tag TEXT NOT NULL);
        CREATE TABLE field (path TEXT NOT NULL, key TEXT NOT NULL, value TEXT NOT NULL);
        CREATE INDEX tag_on_tag ON tag(tag);
        CREATE INDEX field_on_key ON field(key);
        INSERT INTO note VALUES ('a.md', 'a', \(mtime("a.md"))), ('b.md', 'b', \(mtime("b.md")));
        INSERT INTO note_fts (path, title, body) VALUES ('b.md', 'b', 'stored beta [[a]] #tagged');
        INSERT INTO note_fts (path, title, body) VALUES ('a.md', 'a', 'stored alpha');
        INSERT INTO link VALUES ('b.md', 'a', 12);
        INSERT INTO tag VALUES ('b.md', 'tagged');
        """, at: dbURL)

    guard let index = try? SearchIndex(vaultRoot: vault) else { expect(false, "earlier index opens"); return }
    func found(_ q: String) -> [String] { ((try? index.search(q)) ?? []).map(\.path) }
    expectEqual(try? index.reindexAll(vault: vault), 0, "an earlier version's index isn't rebuilt")
    expectEqual(found("stored alpha"), ["a.md"], "its text is still found")
    expectEqual(((try? index.search("#tagged")) ?? []).map { "\($0.path) \($0.snippet.contains("beta"))" },
                ["b.md true"], "a tag search shows its own note's text")
    let back = (try? index.backlinks(of: "a.md")) ?? []
    expectEqual(back.map { "\($0.sourcePath) \($0.snippet.contains("beta"))" }, ["b.md true"],
                "a backlink shows its own note's text")

    try? "fresh gamma".write(to: vault.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
    for _ in 0..<2 { try? index.reindex(paths: ["a.md"], vault: vault) }
    expectEqual(found("fresh gamma"), ["a.md"], "an edited note has one entry")
    expectEqual(found("stored alpha"), [], "an edited note's earlier text is gone")
    expectEqual(found("stored beta"), ["b.md"], "the other note is untouched by it")
    try? index.remove(paths: ["b.md"])
    expectEqual(found("stored beta"), [], "a removed note's text is gone")
    expectEqual(found("fresh gamma"), ["a.md"], "the remaining note is still found")

    // An earlier version of the app, run on this index again, replaces rows its own way.
    run(sql: """
        INSERT OR REPLACE INTO note (path, title, mtime) VALUES ('a.md', 'a', \(mtime("a.md")));
        DELETE FROM note_fts WHERE path = 'a.md';
        INSERT INTO note_fts (path, title, body) VALUES ('a.md', 'a', 'older app wrote this');
        """, at: dbURL)
    try? fm.removeItem(at: vault.appendingPathComponent("b.md"))
    expectEqual(try? index.reindexAll(vault: vault), 1, "a row an earlier version wrote is indexed again")
    expectEqual(found("older app"), [], "leaving nothing behind")
    expectEqual(found("fresh gamma"), ["a.md"], "and one entry for the note")
}

private func run(sql: String, at url: URL) {
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { expect(false, "sqlite opens"); return }
    defer { sqlite3_close(db) }
    let ok = sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    expect(ok, "sqlite: \(ok ? "ok" : String(cString: sqlite3_errmsg(db)))")
}

/// A burst of requests costs the running scan and one more, which sees everything
/// written before the last request; a scan of a vault since closed reports nothing.
func reindexCoalescingChecks() {
    let fm = FileManager.default
    func makeVault() -> URL {
        let vault = fm.temporaryDirectory.appendingPathComponent("mk-burst-\(UUID().uuidString)")
        try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
        for i in 0..<50 {
            try? "note \(i)".write(to: vault.appendingPathComponent("n\(i).md"), atomically: true, encoding: .utf8)
        }
        return vault
    }
    let a = makeVault(), b = makeVault()
    defer {
        for v in [a, b] {
            try? fm.removeItem(at: v)
            try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: v))
        }
    }
    let s = AppState(defaults: UserDefaults(suiteName: "mk-burst-\(UUID().uuidString)")!)
    var finished = 0
    let sub = s.$searchIndexUpdatedAt.dropFirst().sink { _ in finished += 1 }
    defer { sub.cancel() }
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(1)) }

    s.openVault(at: a)
    for _ in 0..<30 { s.scheduleReindex() }
    try? "written late xylophone".write(to: a.appendingPathComponent("n7.md"), atomically: true, encoding: .utf8)
    s.scheduleReindex()
    settle()
    expect((1...4).contains(finished), "31 requests in a row are a few scans, not one each (\(finished))")
    expectEqual(((try? s.searchIndex?.search("xylophone")) ?? []).map(\.path), ["n7.md"],
                "the last scan sees what was written before the last request")

    // The watcher is stopped with its vault, so all of `a`'s scans are asked for here.
    finished = 0
    s.scheduleReindex()
    s.openVault(at: b)
    settle()
    expectEqual(finished, 1, "only the open vault's scan reports")
    expectEqual((try? s.searchIndex?.indexedCount()) ?? 0, 50, "and the open vault is indexed")
}
