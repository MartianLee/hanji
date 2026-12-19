import Foundation
import AppCore
import VaultKit

/// The order saves happen in, and what becomes of each — on the coordinator
/// alone: no tabs, no debounce, and the main loop runs only where a check says.
func saveCoordinatorChecks() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hanji-saves-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    let vault = Vault(root: root)
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    func put(_ name: String, _ text: String) { try? text.write(to: url(name), atomically: true, encoding: .utf8) }
    func read(_ name: String) -> String? { try? String(contentsOf: url(name), encoding: .utf8) }
    func lock(_ name: String, _ on: Bool) { try? fm.setAttributes([.immutable: on], ofItemAtPath: url(name).path) }
    defer { lock("A.md", false); try? fm.removeItem(at: root) }

    /// A.md ("v1") open, with everything the coordinator reports.
    final class Desk {
        private(set) lazy var saves = SaveCoordinator(openNotes: { [unowned self] in open })
        let a: NoteBuffer
        var open: [NoteBuffer]
        var changes = 0, written = 0, failures: [String] = []
        init(_ file: URL) {
            a = NoteBuffer(file: MarkdownFile(url: file), text: "v1")
            open = [a]
            saves.onChange = { [unowned self] in changes += 1 }
            saves.onWritten = { [unowned self] in written += 1 }
            saves.onFailure = { [unowned self] file, _ in failures.append(file.name) }
        }
        func hearBack() {
            let deadline = Date().addingTimeInterval(5)
            while saves.hasSavesInFlight && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            expect(!saves.hasSavesInFlight, "every autosave is accounted for")
        }
    }
    func desk() -> Desk { lock("A.md", false); put("A.md", "v1"); return Desk(url("A.md")) }

    // An explicit save.
    var d = desk()
    expect(d.saves.save(d.a, in: vault), "a clean note has nothing to save")
    expectEqual(d.written, 0, "and writes nothing")
    d.a.text = "v2"
    expect(d.saves.save(d.a, in: vault), "a save succeeds")
    expectEqual(read("A.md"), "v2", "on disk by the time it returns")
    expect(!d.a.isDirty, "and the note is clean")
    expectEqual(d.written, 1, "reported once")

    // An explicit save after an autosave still in flight has the last word.
    d.a.text = "older"
    d.saves.autosave(d.a, in: vault)
    expect(!d.a.isDirty, "an autosave marks the note clean at once")
    expect(d.saves.hasSavesInFlight, "while it is in flight")
    d.a.text = "newer"
    expect(d.saves.save(d.a, in: vault), "a save right behind it succeeds")
    expectEqual(read("A.md"), "newer", "and lands after it")
    d.hearBack()
    expect(!d.a.isDirty && d.a.externalConflict == nil, "the note is clean, with no conflict with itself")

    // Several in a row land in order.
    for i in 1...20 { d.a.text = "edit \(i)"; d.saves.autosave(d.a, in: vault) }
    d.saves.settle()
    expectEqual(read("A.md"), "edit 20", "settling waits for every autosave, the last one last")
    expect(!d.a.isDirty, "and the note is clean")
    d.hearBack()

    // Our own text on disk mid-save isn't someone else's; anything else is.
    d = desk()
    d.a.text = "v2"
    d.saves.autosave(d.a, in: vault)
    d.saves.diskHolds("v1", for: d.a)
    d.saves.diskHolds("v2", for: d.a)
    expectEqual(d.a.externalConflict, nil, "the text before and after an autosave in flight is ours")
    d.saves.diskHolds("theirs", for: d.a)
    expectEqual(d.a.externalConflict, "theirs", "anything else is a conflict, though the note looks clean")
    expectEqual(d.a.text, "v2", "not a reason to reload over the edit")
    d.hearBack()

    // With nothing in flight: a clean note follows the disk, an edited one asks.
    d = desk()
    d.saves.diskHolds("v1", for: d.a)
    expectEqual(d.changes, 0, "the same text is no change")
    d.saves.diskHolds("theirs", for: d.a)
    expectEqual(d.a.text, "theirs", "a clean note takes the version on disk")
    expect(!d.a.isDirty && d.a.externalConflict == nil, "without a conflict")
    d.a.text = "mine"
    d.saves.diskHolds("theirs 2", for: d.a)
    d.saves.diskHolds("theirs 3", for: d.a)
    expectEqual(d.a.externalConflict, "theirs 3", "an edited one keeps its text and offers the latest")
    expectEqual(d.a.text, "mine", "its own text untouched")

    // A conflict or a missing file pauses saving.
    expect(!d.saves.save(d.a, in: vault), "a note in conflict doesn't save")
    d.saves.autosave(d.a, in: vault)
    expect(!d.saves.hasSavesInFlight, "nor autosave")
    expectEqual(read("A.md"), "v1", "nothing is written")
    put("A.md", "theirs 4")
    d.saves.takeDiskVersion(d.a, in: vault)
    expectEqual(d.a.text, "theirs 4", "taking the disk version reads what's there now")
    expect(!d.a.isDirty && d.a.externalConflict == nil, "and settles the conflict")
    d.a.text = "mine"
    d.saves.diskHolds("theirs 5", for: d.a)
    put("A.md", "theirs 5")
    expect(d.saves.keepMine(d.a, in: vault), "keeping mine writes it")
    expectEqual(read("A.md"), "mine", "over the other version")
    d.a.text = "edit"
    d.a.missingOnDisk = true
    try? fm.removeItem(at: url("A.md"))
    expect(!d.saves.save(d.a, in: vault), "a note whose file vanished doesn't save")
    expectEqual(read("A.md"), nil, "or come back by itself")
    expect(d.saves.writeBack(d.a, in: vault), "until asked to")
    expectEqual(read("A.md"), "edit", "with its text")
    expect(!d.a.isDirty && !d.a.missingOnDisk, "and is an ordinary saved note again")

    // Blocked and failed autosaves are known as soon as anyone asks — once.
    d = desk()
    d.a.text = "mine"
    put("A.md", "theirs")
    d.saves.autosave(d.a, in: vault)
    d.saves.settle()
    expect(d.a.isDirty, "a blocked autosave leaves the note unsaved")
    expectEqual(d.a.externalConflict, "theirs", "in conflict")
    expectEqual(read("A.md"), "theirs", "the disk untouched")
    expect(d.saves.keepMine(d.a, in: vault), "settled before its callback")
    d.hearBack()
    expectEqual(d.a.externalConflict, nil, "it doesn't come back with it")
    lock("A.md", true)
    d.a.text = "unwritable"
    d.saves.autosave(d.a, in: vault)
    d.saves.settle()
    d.hearBack()
    expect(d.a.isDirty, "a failed autosave leaves the note unsaved")
    expectEqual(d.failures, ["A.md"], "and is reported once")
    expect(!d.saves.save(d.a, in: vault), "a failed save says so")
    expectEqual(d.failures, ["A.md", "A.md"], "and is reported")

    // A run that never lands goes back to the version before the first of them.
    for (what, theirs) in [("blocked", "theirs" as String?), ("failed", nil)] {
        d = desk()
        if let theirs { put("A.md", theirs) } else { lock("A.md", true) }
        for text in ["one", "two", "one"] { d.a.text = text; d.saves.autosave(d.a, in: vault) }
        d.saves.settle()
        expectEqual(d.a.savedText, "v1", "\(what) in a row: back to what was last on disk")
        expect(d.a.isDirty, "\(what) in a row: unsaved")
        expectEqual(d.a.externalConflict, theirs, "\(what) in a row: in conflict only with someone else's version")
        d.hearBack()
    }
    d = desk()
    lock("A.md", true)
    d.a.text = "unwritable"

    // Closing down names what is still only in memory, and saves the rest.
    put("B.md", "b")
    let b = NoteBuffer(file: MarkdownFile(url: url("B.md")), text: "b")
    d.open.append(b)
    b.text = "b2"
    expectEqual(d.saves.saveAll(d.open, in: vault).map(\.file.name), ["A.md"], "only the note that can't be written is left")
    expectEqual(read("B.md"), "b2", "the other is saved")
    lock("A.md", false)
    expectEqual(d.saves.saveAll(d.open, in: vault).count, 0, "and then that one too")
    expectEqual(read("A.md"), "unwritable", "on disk")

    // A note closed before its autosave reports back has nobody left to tell.
    d = desk()
    d.a.text = "v2"
    d.saves.autosave(d.a, in: vault)
    d.open = []
    d.hearBack()
    expectEqual(read("A.md"), "v2", "the write still lands")
}
