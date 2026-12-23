import Foundation
import AppCore
import MarkdownCore
import MKSearchKit
import VaultKit

private func tempFolder(_ name: String) -> URL {
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        .appendingPathComponent("hanji-\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// The versions kept: what makes one, what goes into the last one, and limits.
func noteHistoryChecks() {
    let dir = tempFolder("history")
    defer { try? FileManager.default.removeItem(at: dir) }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    guard let h = try? NoteHistory(file: dir.appendingPathComponent("h.db"), now: { now }) else { return expect(false, "opens") }
    func texts(_ path: String) -> [String?] { ((try? h.versions(of: path)) ?? []).map { try? h.text(of: $0) } }

    h.record("A.md", before: "one", after: "one two", by: .hanji)
    expectEqual(texts("A.md"), ["one two", "one"], "the first change keeps what was there, newest first")
    now += 60
    h.record("A.md", before: "one two", after: "one two three", by: .hanji)
    expectEqual(texts("A.md"), ["one two three", "one"], "typing on goes into the same version")
    now += 60
    h.record("A.md", before: "one two three", after: "theirs", by: .others)
    expectEqual(texts("A.md"), ["theirs", "one two three", "one"], "another app's change is its own version")
    h.record("A.md", before: "one two three", after: "theirs", by: .others)
    expectEqual(texts("A.md").count, 3, "the same text again isn't a version")
    h.record("T.md", before: "0", after: "1", by: .others); now += 30
    h.record("T.md", before: "1", after: "2", by: .others); now += 40
    h.record("T.md", before: "2", after: "3", by: .others)
    expectEqual(texts("T.md"), ["3", "2", "0"], "a tool's edits within a minute are one version")
    h.move(from: "T.md", to: "Dir 9/T.md")
    now += 5
    h.record("A.md", before: "theirs", after: "theirs, mine", by: .hanji)
    expectEqual(texts("A.md").count, 4, "nor does ours go into theirs")
    now += 601
    h.record("A.md", before: "theirs, mine", after: "later", by: .hanji)
    expectEqual(texts("A.md").count, 5, "after ten minutes a new version starts")
    let all = (try? h.versions(of: "A.md")) ?? []
    expectEqual(all.map(\.author), [.hanji, .hanji, .others, .hanji, .earlier], "who made each")

    // Created and deleted by another app.
    h.record("Dir/B.md", before: nil, after: "b", by: .others)
    h.record("Dir/B.md", before: "b", after: nil, by: .others)
    let b = (try? h.versions(of: "Dir/B.md")) ?? []
    expectEqual(b.map(\.kind), [.deleted, .created], "a note made and one taken away")
    expectEqual(texts("Dir/B.md"), [nil, "b"], "the deleted note's text is still there")
    h.record("C.md", before: "c text", after: nil, by: .others)
    expectEqual(texts("C.md"), [nil, "c text"], "also when nothing was kept of it before")

    // Every note's changes by other apps.
    expectEqual(Set(((try? h.changesByOthers(limit: 10)) ?? []).map(\.path)), ["A.md", "Dir/B.md", "C.md", "Dir 9/T.md"], "what others changed, vault-wide")
    if let deleted = b.first {
        expectEqual((try? h.previous(to: deleted)).flatMap { $0 }.flatMap { try? h.text(of: $0) }, "b", "the version before one")
    }

    h.move(from: "Dir", to: "Dir 2")
    expectEqual(texts("Dir 2/B.md").count, 2, "a renamed folder's notes keep their versions")
    expectEqual(texts("Dir/B.md").count, 0, "under the new name only")
    h.record("Dir 20/x.md", before: "x", after: "y", by: .others)
    h.move(from: "Dir 2", to: "Z")
    expectEqual(texts("Dir 20/x.md").count, 2, "a folder with a longer name isn't it")

    // Korean, decomposed: the same bytes come back.
    let korean = "한글 노트\n".decomposedStringWithCanonicalMapping
    h.record("K.md", before: "x", after: korean, by: .others)
    expect((texts("K.md").first ?? nil).map { ($0 as NSString).isEqual(to: korean) } ?? false, "text comes back unit for unit")

    // Limits: 90 days, then size, oldest first.
    now += 91 * 86_400
    h.record("New.md", before: "p", after: "q", by: .hanji)
    h.prune()
    expectEqual(texts("A.md").count, 0, "versions go after 90 days")
    expectEqual(texts("New.md").count, 2, "newer ones stay")
    now += 700
    let noise = String((0..<40_000).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
    h.record("Big.md", before: "s", after: noise, by: .hanji)
    h.prune(maxBytes: 20_000)
    expectEqual(texts("New.md").count, 0, "over the size limit the oldest go")
    h.record("Huge.md", before: "s", after: String(repeating: "a", count: 3_000_000), by: .others)
    expectEqual(texts("Huge.md").count, 0, "a file too large for a note isn't kept")
}

/// The lines a comparison shows.
func diffRowsChecks() {
    let old = (1...20).map { "line \($0)" }.joined(separator: "\n")
    let new = old.replacingOccurrences(of: "line 10\n", with: "line ten\nand more\n")
    expectEqual(LineDiff(from: old, to: new).rows(context: 2),
                [.skipped(7), .same("line 8"), .same("line 9"), .removed("line 10"), .added("line ten"), .added("and more"),
                 .same("line 11"), .same("line 12"), .skipped(8)], "changes with the lines around them")
    expectEqual(LineDiff(from: old, to: old).rows(context: 2), [.skipped(20)], "nothing changed")
    expectEqual(LineDiff(from: "a\nb\nc\nd", to: "A\nb\nc\nD").rows(context: 1),
                [.removed("a"), .added("A"), .same("b"), .same("c"), .removed("d"), .added("D")], "no gap where none is left out")
    expectEqual(LineDiff(from: "a\nx\ny\nz\nb", to: "A\nx\ny\nz\nB").rows(context: 1),
                [.removed("a"), .added("A"), .same("x"), .same("y"), .same("z"), .removed("b"), .added("B")], "one line is shown, not \u{201C}1 line\u{201D}")
}

/// Versions of a real vault: what other apps do to notes that aren't open too.
func vaultHistoryChecks() {
    let root = tempFolder("vault"), folder = tempFolder("versions")
    defer { for u in [root, folder] { try? FileManager.default.removeItem(at: u) } }
    func write(_ name: String, _ text: String) {
        let url = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    func disk(_ name: String) -> String? { try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }
    func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    func wait(_ what: String, _ done: () -> Bool) {
        let start = Date()
        while !done(), Date().timeIntervalSince(start) < 10 { pump(0.05) }
        expect(done(), what)
    }
    write("Open.md", "open\n"); write("Other.md", "other one\nother two\n"); write("Gone.md", "gone\n"); write("Dir/In.md", "in\n")
    let suite = "hanji.checks.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    defer { defaults.removePersistentDomain(forName: suite) }
    let s = AppState(defaults: defaults, autosaveInterval: 0.1, historyFolder: folder)
    s.openVault(at: root)
    guard let h = s.history else { return expect(false, "the vault has a history") }
    func versions(_ path: String) -> [NoteVersion] { (try? h.versions(of: path)) ?? [] }
    wait("setup: indexed") { (try? s.searchIndex?.indexedCount()) == 4 }
    pump(0.3)
    expect(["Open.md", "Other.md", "Gone.md", "Dir/In.md"].allSatisfy { versions($0).isEmpty }, "a vault seen for the first time has none")

    s.open(MarkdownFile(url: root.appendingPathComponent("Open.md")))
    s.activeText = "open, mine\n"
    wait("our own edit is kept") { versions("Open.md").count == 2 }
    expectEqual(versions("Open.md").map(\.author), [.hanji, .earlier], "as ours")

    write("Other.md", "other one\nother 2\n")
    wait("a note that isn't open, changed by another app") { versions("Other.md").count == 2 }
    expectEqual(versions("Other.md").first?.author, .others, "as theirs")
    try? FileManager.default.removeItem(at: root.appendingPathComponent("Gone.md"))
    wait("a note another app deleted") { versions("Gone.md").first?.kind == .deleted }
    write("Made.md", "made\n")
    wait("a note another app made") { versions("Made.md").first?.kind == .created }
    expectEqual(Set(((try? h.changesByOthers(limit: 9)) ?? []).map(\.path)), ["Other.md", "Gone.md", "Made.md"], "all their changes, and none of ours")

    // Our own file operations aren't another app's.
    _ = try? s.rename(root.appendingPathComponent("Other.md"), to: "Renamed")
    _ = try? s.rename(root.appendingPathComponent("Dir"), to: "Folder")
    s.delete(root.appendingPathComponent("Made.md"))
    _ = s.newNote()
    wait("setup: indexed again") { (try? s.searchIndex?.search("path:Folder"))?.isEmpty == false }
    pump(0.6)
    expectEqual(versions("Renamed.md").count, 2, "a renamed note keeps its versions")
    expect(versions("Folder/In.md").isEmpty, "a note in a renamed folder isn't new")
    expectEqual(((try? h.changesByOthers(limit: 9)) ?? []).count, 3, "renaming, trashing and creating here add none")
    s.undoLastFileOperation(); s.undoLastFileOperation(); s.undoLastFileOperation(); s.undoLastFileOperation()
    pump(0.6)
    expectEqual(versions("Other.md").count, 2, "nor does undoing them: the versions go back with the name")
    expectEqual(((try? h.changesByOthers(limit: 9)) ?? []).count, 3, "and nothing is taken for another app's")

    // Restoring.
    guard let before = versions("Other.md").last, let gone = versions("Gone.md").last else { return expect(false, "setup: versions") }
    expect(s.restore(before), "restore a note that isn't open")
    expectEqual(disk("Other.md"), "other one\nother two\n", "it's back on disk")
    expect(s.restore(gone), "restore a deleted note")
    expectEqual(disk("Gone.md"), "gone\n", "it's back")
    s.openNote(relativePath: "Open.md"); pump(0.2)
    s.activeText = "typed and not saved yet\n"
    guard let first = versions("Open.md").last else { return }
    expect(s.restore(first), "restore the open note")
    expectEqual(s.activeText, "open\n", "it's showing")
    expectEqual(disk("Open.md"), "open\n", "and on disk")
    pump(0.6)
    expect(versions("Open.md").contains { (try? h.text(of: $0)) == "typed and not saved yet\n" }, "what it replaced is kept, even just typed")
    expect(s.placesChangedByOthers.isEmpty, "restoring isn't another app's change")

    // Not while a conflict waits on the user.
    s.activeText = "mine\n"
    write("Open.md", "theirs\n")
    wait("setup: conflict") { s.externalConflict != nil }
    expect(!s.restore(first), "not while a conflict waits")
    expectEqual(s.activeText, "mine\n", "the edits are untouched")
    s.resolveConflictReloadingDisk()

    // Changed while Hanji was closed.
    let t = AppState(defaults: defaults, historyFolder: folder)
    s.openVault(at: folder, restoringWorkspace: false)
    write("Dir/In.md", "in, while closed\n")
    t.openVault(at: root, restoringWorkspace: false)
    func later() -> [NoteVersion] { (try? t.history?.versions(of: "Dir/In.md")) ?? [] }
    wait("a change made while closed is kept") { later().count == 2 }
    expectEqual(later().first?.author, .whileClosed, "with no telling who made it")
    t.openNote(relativePath: "Dir/In.md")
    t.activeText = "typed, then quit\n"
    _ = t.saveAllForClose()
    expectEqual(later().first?.author, .hanji, "what's saved on the way out is known to be ours")
    let none = AppState(defaults: defaults)
    none.openVault(at: root, restoringWorkspace: false)
    expect(none.history == nil, "no folder given, no history")
}
