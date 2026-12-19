import Foundation
import Combine
import AppCore
import MKSearchKit

/// Quitting or switching vaults must first put every edit on disk — including
/// one still waiting on the autosave debounce or in flight on the save queue —
/// and name whatever it couldn't, instead of dropping it.
func quitChecks() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hanji-quit-\(UUID().uuidString)")
    let other = fm.temporaryDirectory.appendingPathComponent("hanji-quit-other-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    try? fm.createDirectory(at: other, withIntermediateDirectories: true)
    let a = root.appendingPathComponent("A.md")
    try? "a".write(to: a, atomically: true, encoding: .utf8)
    try? "b".write(to: root.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)
    func lock(_ on: Bool) { try? fm.setAttributes([.immutable: on], ofItemAtPath: a.path) }
    defer { lock(false); try? fm.removeItem(at: root); try? fm.removeItem(at: other) }
    func disk() -> String? { try? String(contentsOf: a, encoding: .utf8) }
    func pump(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    let s = AppState(defaults: UserDefaults(suiteName: "mk-quit-\(UUID().uuidString)")!, autosaveInterval: 0.05)
    s.openVault(at: root)
    s.open(s.files.first { $0.name == "A.md" }!, newTab: true)

    // Typed just before ⌘Q, debounce not yet fired.
    s.activeText = "typed right before quit"
    expectEqual(s.saveAllForClose(), [], "everything could be saved")
    expectEqual(disk(), "typed right before quit", "the pending edit is on disk before quitting")

    // An autosave that fails while in flight is still caught.
    lock(true)
    s.activeText = "can't be written"
    pump(0.12)   // let the debounced autosave start
    expectEqual(s.saveAllForClose(), ["A.md"], "a note that couldn't be saved is named")
    expect(s.isDirty, "and is still dirty")
    s.notice = nil
    lock(false)
    expectEqual(s.saveAllForClose(), [], "once writable, closing saves it")
    expectEqual(disk(), "can't be written", "with the latest text")

    // A pending conflict blocks too, including in a background tab.
    s.activeText = "mine"
    try? "theirs".write(to: a, atomically: true, encoding: .utf8)
    s.reloadTree()
    s.open(s.files.first { $0.name == "B.md" }!, newTab: true)
    expectEqual(s.saveAllForClose(), ["A.md"], "a background tab in conflict is named")
    expectEqual(disk(), "theirs", "and its disk version isn't overwritten")

    // Switching vaults with work that can't be saved stays put and says why.
    s.openVault(at: other)
    expectEqual(s.vaultRoot?.standardizedFileURL, root.standardizedFileURL, "the vault switch is refused")
    expect(s.tabs.contains { $0.file.name == "A.md" }, "the conflicted tab is still open")
    expect(s.notice?.message.contains("A.md") == true, "and the user is told which note needs attention")
}

/// Type `text` into the open note and run `body` once its autosave is on the
/// save queue but before the main queue has heard how it went; `before` runs
/// just ahead of the autosave. No timing: the run loop runs a `perform`ed block
/// right after the timer that started the autosave, ahead of anything waiting on
/// the main queue — the autosave's result and the vault watcher included.
private func whileAutosaving(_ s: AppState, _ text: String, before: @escaping () -> Void = {},
                             _ body: @escaping () -> Void) {
    var ran = false
    let started = s.$savedText.dropFirst().first { $0 == text }.sink { _ in
        before()
        RunLoop.main.perform {
            expect(s.hasSavesInFlight, "setup: the main queue hasn't heard from the autosave of \(text)")
            body()
            ran = true
        }
    }
    s.activeText = text
    let deadline = Date().addingTimeInterval(5)
    while !ran && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    started.cancel()
    expect(ran, "setup: the autosave of \(text) started")
}

/// Run `body` from the main queue: until it returns nothing else on that queue
/// runs, even while it spins the run loop — timers fire, but autosaves can't
/// report back.
private func holdingMainQueue(_ body: @escaping () -> Void) {
    var ran = false
    DispatchQueue.main.async { body(); ran = true }
    let deadline = Date().addingTimeInterval(20)
    while !ran && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    expect(ran, "setup: ran on the main queue")
}

/// An autosave that stopped because the note changed on disk is as unsaved as
/// one that failed. Quitting, switching vaults or leaving the note right then —
/// before the banner is up — must see that, keep both versions and say so.
func quitDuringAutosaveChecks() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("hanji-quitauto-\(UUID().uuidString)")
    let other = fm.temporaryDirectory.appendingPathComponent("hanji-quitauto-other-\(UUID().uuidString)")
    try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    try? fm.createDirectory(at: other, withIntermediateDirectories: true)
    let a = root.appendingPathComponent("A.md")
    func put(_ text: String) { try? text.write(to: a, atomically: true, encoding: .utf8) }
    func lock(_ on: Bool) { try? fm.setAttributes([.immutable: on], ofItemAtPath: a.path) }
    func disk() -> String? { try? String(contentsOf: a, encoding: .utf8) }
    defer {
        lock(false)
        for vault in [root, other] {
            try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)); try? fm.removeItem(at: vault)
        }
    }
    try? "b".write(to: root.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)

    /// A.md ("v1" on disk) open in a fresh AppState.
    func withNote(_ body: (AppState) -> Void) {
        put("v1")
        let suite = "mk-quitauto-\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let s = AppState(defaults: UserDefaults(suiteName: suite)!, autosaveInterval: 0.05)
        s.openVault(at: root)
        s.openNote(relativePath: "A.md", newTab: true)
        body(s)
        lateCallback(s)                          // while this vault's files are still here
    }
    func lateCallback(_ s: AppState) {
        let deadline = Date().addingTimeInterval(5)
        while s.hasSavesInFlight && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect(!s.hasSavesInFlight, "the autosave is accounted for")
    }
    func expectBothKept(_ s: AppState, _ what: String) {
        expectEqual(disk(), "theirs", "\(what): the version on disk is kept")
        expectEqual(s.selectedFile?.name, "A.md", "\(what): the note is still open")
        expectEqual(s.activeText, "mine", "\(what): with the local edit")
        expect(s.isDirty, "\(what): marked unsaved")
        expectEqual(s.externalConflict, "theirs", "\(what): and the banner offers the other version")
    }

    withNote { s in
        whileAutosaving(s, "mine", before: { put("theirs") }) {
            expectEqual(s.saveAllForClose(), ["A.md"], "quit: the blocked note is named")
            expectBothKept(s, "quit")
            s.resolveConflictKeepingMine()
        }
        lateCallback(s)
        expectEqual(s.externalConflict, nil, "a conflict settled before the late callback stays settled")
        expectEqual(disk(), "mine", "with the version chosen")
        expectEqual(s.saveAllForClose(), [], "and nothing holds up the quit any more")
    }
    withNote { s in
        whileAutosaving(s, "mine", before: { put("theirs") }) {
            s.openVault(at: other)
            expectEqual(s.vaultRoot, root, "switch: the vault stays open")
            expect(s.notice?.message.contains("A.md") == true, "switch: the user is told which note")
            expectBothKept(s, "switch")
        }
    }
    withNote { s in
        whileAutosaving(s, "mine", before: { put("theirs") }) {
            s.closeTab(s.activeTabID!)
            expect(s.notice?.message.contains("A.md") == true, "close: the user is told which note")
            expectBothKept(s, "close")
        }
    }
    withNote { s in
        whileAutosaving(s, "mine", before: { put("theirs") }) {
            s.openNote(relativePath: "B.md")
            expect(s.notice?.message.contains("A.md") == true, "leave: the user is told which note")
            expectBothKept(s, "leave")
        }
    }
    // The same for an autosave that fails outright.
    withNote { s in
        whileAutosaving(s, "mine", before: { lock(true) }) {
            s.closeTab(s.activeTabID!)
            expectEqual(s.activeText, "mine", "close: an edit that couldn't be written stays open")
            expect(s.isDirty, "close: marked unsaved")
        }
        lock(false)
    }
    // Two autosaves held up on a slow disk, neither of which gets there: the note
    // goes back to the version before both, not to the first one's text — that
    // was never saved either, and typing back to it is still an unsaved edit.
    for (what, blocked) in [("blocked", true), ("failed", false)] {
        withNote { s in
            holdingMainQueue {
                if blocked { put("theirs") } else { lock(true) }
                for text in ["mine", "mine, longer"] {
                    s.activeText = text
                    let deadline = Date().addingTimeInterval(5)
                    while s.savedText != text && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    expectEqual(s.savedText, text, "setup: the autosave of \(text) started")
                }
                s.activeText = "mine"
                expectEqual(s.saveAllForClose(), ["A.md"], "two \(what) autosaves: the note is named")
            }
            expectEqual(s.savedText, "v1", "two \(what) autosaves: what was last saved is the version before them")
            expect(s.isDirty, "two \(what) autosaves: marked unsaved")
            expectEqual(s.externalConflict, blocked ? "theirs" : nil, "two \(what) autosaves: in conflict only with someone else's version")
            lock(false)
        }
    }
    // Nothing in the way: an autosave in flight just lands, and the app goes on.
    withNote { s in
        whileAutosaving(s, "mine") {
            expectEqual(s.saveAllForClose(), [], "a successful autosave doesn't hold up the quit")
            expectEqual(disk(), "mine", "and is on disk by then")
        }
        whileAutosaving(s, "mine, longer") {
            s.openVault(at: other)
            expectEqual(s.vaultRoot, other, "nor a vault switch")
            expectEqual(disk(), "mine, longer", "which waits for it to land")
        }
        expectEqual(s.notice?.title, nil, "with nothing to report")
    }
}
