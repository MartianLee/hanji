import Foundation
import AppCore
import MKSearchKit

/// A FileManager whose moves and trashing can be made to fail, with a Trash of
/// its own (so the checks leave the user's alone).
private final class FaultyFiles: FileManager, @unchecked Sendable {
    let trash: URL
    var failsMove: (_ from: URL, _ to: URL) -> Bool = { _, _ in false }
    var failsTrash = false
    var willTrash: (URL) -> Void = { _ in }

    init(trash: URL) {
        self.trash = trash
        super.init()
        try? createDirectory(at: trash, withIntermediateDirectories: true)
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if failsMove(srcURL, dstURL) { throw CocoaError(.fileWriteOutOfSpace) }
        try super.moveItem(at: srcURL, to: dstURL)
    }

    override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        willTrash(url)
        if failsTrash { throw CocoaError(.fileWriteNoPermission) }
        let dest = trash.appendingPathComponent("\(UUID().uuidString) \(url.lastPathComponent)")
        try super.moveItem(at: url, to: dest)
        resultingItemURL?.pointee = dest as NSURL
    }
}

/// A vault of `notes` open in an AppState over a `FaultyFiles`.
private final class FaultyVault {
    let parent: URL, root: URL, files: FaultyFiles, s: AppState
    private let suite = "mk-faulty-\(UUID().uuidString)"

    init(_ notes: [String: String]) {
        parent = FileManager.default.temporaryDirectory.appendingPathComponent("hanji-faulty-\(UUID().uuidString)")
        root = parent.appendingPathComponent("vault")
        files = FaultyFiles(trash: parent.appendingPathComponent("trash"))
        s = AppState(defaults: UserDefaults(suiteName: suite)!, fileManager: files)
        for (path, text) in notes { put(path, text) }
        s.openVault(at: root)
    }
    func close() {
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] { lock(path, false) }
        try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: root))
        try? FileManager.default.removeItem(at: parent)
        UserDefaults().removePersistentDomain(forName: suite)
    }
    func url(_ path: String) -> URL { root.appendingPathComponent(path) }
    func put(_ path: String, _ text: String) {
        try? FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url(path), atomically: true, encoding: .utf8)
    }
    func read(_ path: String) -> String? { try? String(contentsOf: url(path), encoding: .utf8) }
    func remove(_ path: String) { try? FileManager.default.removeItem(at: url(path)) }
    func permissions(_ path: String, _ mode: Int) {
        try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url(path).path)
    }
    /// Readable, but nothing can be written to it.
    func lock(_ path: String, _ on: Bool) {
        try? FileManager.default.setAttributes([.immutable: on], ofItemAtPath: url(path).path)
    }
    func says(_ text: String) -> Bool { s.notice?.message.contains(text) == true }
    var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasSuffix(".tmp") }
    }
}

/// Undoing a rename or move puts the note back first and its links after, so a
/// move that can't happen leaves every link pointing at where the note still is.
func renameUndoFailureChecks() {
    let v = FaultyVault(["A.md": "see [[B]]", "B.md": "I am [[B]]"])
    defer { v.close() }
    let s = v.s
    s.openNote(relativePath: "B.md", newTab: true)
    _ = try? s.rename(v.url("B.md"), to: "C")
    expectEqual(v.read("A.md"), "see [[C]]", "setup: the link followed the rename")
    v.put("B.md", "a new B")

    s.undoLastFileOperation()
    expectEqual(v.read("A.md"), "see [[C]]", "a rename that can't be undone leaves its links alone")
    expectEqual(v.read("C.md"), "I am [[C]]", "and the note where it is")
    expectEqual(v.read("B.md"), "a new B", "and the note that took its old name")
    expectEqual(s.selectedFile?.name, "C.md", "its tab still shows it")
    expect(v.says("B.md") && v.says("C.md"), "the user is told what is in the way of what")
    expect(s.canUndoFileOperation, "the undo can be tried again")
    // Moved away in Hanji, that note would be the next undo: straight back.
    expect(v.says("Finder"), "and to clear the way outside Hanji")

    s.notice = nil
    v.remove("B.md")
    s.undoLastFileOperation()
    expectEqual(v.read("B.md"), "I am [[B]]", "once the name is free, undo puts the note back, its own links too")
    expectEqual(v.read("A.md"), "see [[B]]", "and the links to it")
    expectEqual(v.read("C.md"), nil, "leaving nothing behind")
    expectEqual(s.selectedFile?.name, "B.md", "its tab follows")
    expectEqual(s.notice, nil, "with nothing to report")
    expect(!s.canUndoFileOperation, "and nothing left to undo")

    // The renamed note is gone: there is nothing to put back, now or later.
    _ = try? s.rename(v.url("B.md"), to: "C")
    v.remove("C.md")
    s.undoLastFileOperation()
    expectEqual(v.read("A.md"), "see [[C]]", "with the note gone, its links are left alone")
    expect(v.says("C.md"), "the user is told it's gone")
    expect(!s.canUndoFileOperation, "and it doesn't block undoing what came before")
}

/// A folder's notes go back with their own links, which were rewritten at the
/// paths they had after the move.
func folderUndoChecks() {
    let v = FaultyVault(["Hub.md": "[[Old/P]]", "Old/P.md": "I am [[Old/P]]", "Dest/x.md": ""])
    defer { v.close() }
    _ = try? v.s.rename(v.url("Old"), to: "New")
    _ = try? v.s.move(v.url("New"), into: v.url("Dest"))
    expectEqual(v.read("Dest/New/P.md"), "I am [[Dest/New/P]]", "setup: renamed, then moved")
    v.s.undoLastFileOperation()
    expectEqual(v.read("New/P.md"), "I am [[New/P]]", "undoing a folder's move restores the links inside it")
    expectEqual(v.read("Hub.md"), "[[New/P]]", "and those to it")
    v.s.undoLastFileOperation()
    expectEqual(v.read("Old/P.md"), "I am [[Old/P]]", "and so does undoing its rename")
    expectEqual(v.read("Hub.md"), "[[Old/P]]", "with those to it")
    expectEqual(v.s.notice, nil, "with nothing to report")
}

/// A note whose text can't be put back is named, and the next undo tries again.
func undoPartialRestoreChecks() {
    let v = FaultyVault(["A.md": "see [[B]]", "B.md": "b", "Z.md": "also [[B]]"])
    defer { v.close() }
    let s = v.s
    _ = try? s.rename(v.url("B.md"), to: "C")
    v.lock("A.md", true)
    s.undoLastFileOperation()
    expectEqual(v.read("B.md"), "b", "the note goes back")
    expectEqual(v.read("Z.md"), "also [[B]]", "with the links that can be")
    expectEqual(v.read("A.md"), "see [[C]]", "setup: one can't be")
    expect(v.says("A.md") && !v.says("Z.md"), "the user is told which")
    expect(s.canUndoFileOperation, "and can try again")
    s.notice = nil
    v.lock("A.md", false)
    s.undoLastFileOperation()
    expectEqual(v.read("A.md"), "see [[B]]", "which restores it")
    expectEqual(s.notice, nil, "with nothing to report")
    expect(!s.canUndoFileOperation, "and nothing left to undo")

    // One that can't even be read isn't known to have changed.
    _ = try? s.rename(v.url("B.md"), to: "C")
    v.permissions("A.md", 0o000)
    s.undoLastFileOperation()
    expect(v.says("A.md") && !v.says("changed after"), "an unreadable note isn't reported as changed")
    expect(s.canUndoFileOperation, "and its links can be tried again")
    s.notice = nil
    s.undoLastFileOperation()
    expect(s.canUndoFileOperation, "as often as it takes")
    s.notice = nil
    v.permissions("A.md", 0o644)
    s.undoLastFileOperation()
    expectEqual(v.read("A.md"), "see [[B]]", "until it can be read again")
    expect(!s.canUndoFileOperation, "with nothing left to undo")

    // One replaced by something that isn't text has changed.
    _ = try? s.rename(v.url("B.md"), to: "C")
    try? Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: v.url("A.md"))
    s.undoLastFileOperation()
    expect(v.says("changed after"), "a note that isn't text any more is left alone")
    expect(!s.canUndoFileOperation, "for good")
    s.notice = nil
    v.put("A.md", "see [[B]]")
    s.reloadTree()

    // The same for a vault-wide replace.
    _ = s.replaceInVault(find: "see", with: "SEE", caseSensitive: true)
    v.lock("A.md", true)
    s.undoLastFileOperation()
    expect(v.says("A.md"), "a replace that couldn't be undone names the note")
    s.notice = nil
    v.lock("A.md", false)
    s.undoLastFileOperation()
    expectEqual(v.read("A.md"), "see [[B]]", "and the next undo restores it")
}

/// Creating a note over another one: when the new one can't be written, the old
/// one is back at its path — or, failing even that, the user is told where it is.
func createNoteFailureChecks() {
    let v = FaultyVault(["x.md": "old"])
    defer { v.close() }
    let s = v.s
    let x = v.url("x.md").standardizedFileURL
    func isTemp(_ url: URL) -> Bool { url.pathExtension == "tmp" }

    v.files.willTrash = { _ in
        expectEqual(v.leftovers.compactMap { v.read($0) }, ["new"], "the new text is on disk before the old note moves")
    }
    v.files.failsMove = { from, _ in isTemp(from) }
    s.createNote(relativePath: "x.md", text: "new", cursorOffset: 2)
    expectEqual(v.read("x.md"), "old", "a replacement that fails leaves the old note at its path")
    expect(v.says("x.md"), "the user is told")
    expect(!s.canUndoFileOperation, "nothing happened, so there's nothing to undo")
    expectEqual(s.pendingCursorOffset, nil, "and no caret to place")
    expectEqual(v.leftovers, [], "no temp file is left behind")
    s.notice = nil

    v.files.failsTrash = true
    s.createNote(relativePath: "x.md", text: "new", cursorOffset: nil)
    expectEqual(v.read("x.md"), "old", "a note that can't go to the Trash isn't replaced")
    expect(v.says("x.md"), "and the user is told")
    expectEqual(v.leftovers, [], "with no temp file left behind")
    s.notice = nil
    v.files.failsTrash = false

    // Not even the way back works.
    v.files.failsMove = { _, to in to.standardizedFileURL == x }
    s.createNote(relativePath: "x.md", text: "new", cursorOffset: nil)
    guard case .trashed(_, let trashed)? = s.fileOperations.last else {
        expect(false, "a note left in the Trash can be brought back with undo"); return
    }
    expectEqual(try? String(contentsOf: trashed, encoding: .utf8), "old", "the old note is in the Trash")
    expect(v.says(trashed.path), "and the user is told exactly where")
    s.notice = nil
    s.undoLastFileOperation()
    expect(v.says("x.md"), "an undo that fails says so")
    expect(s.canUndoFileOperation, "and can be tried again")
    s.notice = nil
    v.files.failsMove = { _, _ in false }
    s.undoLastFileOperation()
    expectEqual(v.read("x.md"), "old", "which brings the old note back")
    expectEqual(s.notice, nil, "with nothing to report")

    // Over nothing.
    v.files.willTrash = { _ in }
    v.files.failsMove = { from, _ in isTemp(from) }
    s.createNote(relativePath: "y.md", text: "new", cursorOffset: nil)
    expect(v.says("y.md"), "a new note that can't be written is reported")
    expectEqual(v.leftovers, [], "with no temp file left behind")
}

/// Undoing a delete or a replaced note never gives up the note there now for one
/// that doesn't come back.
func trashUndoFailureChecks() {
    let v = FaultyVault(["x.md": "old"])
    defer { v.close() }
    let s = v.s
    let x = v.url("x.md").standardizedFileURL
    s.createNote(relativePath: "x.md", text: "new", cursorOffset: nil)
    expectEqual(v.read("x.md"), "new", "setup: replaced")
    guard case .trashed(_, let trashed)? = s.fileOperations.last else { expect(false, "setup: the old one is in the Trash"); return }

    v.files.failsMove = { from, to in from == trashed && to.standardizedFileURL == x }
    s.undoLastFileOperation()
    expectEqual(v.read("x.md"), "new", "when the old note can't come back, the new one stays")
    expect(v.says("x.md"), "the user is told")
    expect(s.canUndoFileOperation, "and can try again")
    s.notice = nil
    v.files.failsMove = { _, _ in false }
    s.undoLastFileOperation()
    expectEqual(v.read("x.md"), "old", "which brings it back")

    s.createNote(relativePath: "x.md", text: "newer", cursorOffset: nil)
    if case .trashed(_, let gone)? = s.fileOperations.last { try? FileManager.default.removeItem(at: gone) }
    s.undoLastFileOperation()
    expectEqual(v.read("x.md"), "newer", "with the Trash emptied, the note there now stays")
    expect(v.says("x.md"), "the user is told")
    expect(!s.canUndoFileOperation, "and it doesn't block undoing what came before")
    s.notice = nil

    // Undoing a new note sends it to the Trash — or says it couldn't.
    let made = s.newNote(name: "Made")
    v.files.failsTrash = true
    s.undoLastFileOperation()
    expect(made.map { FileManager.default.fileExists(atPath: $0.path) } == true, "setup: it couldn't be trashed")
    expect(v.says("Made.md"), "a new note that can't be undone is reported")
    expect(s.canUndoFileOperation, "and can be tried again")
}
