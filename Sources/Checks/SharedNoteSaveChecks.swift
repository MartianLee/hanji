import Foundation
import AppCore

/// A note open in both panes is one note: whichever pane it is edited in, both
/// see it saved, unsaved, in conflict or missing at the same moment.
func sharedNoteSaveChecks() {
    let v = ProbeVault("sharedsave", files: ["A.md": "v1", "B.md": "b"])
    defer { v.lock("A.md", false); v.cleanup() }
    let s = v.s
    v.open("A.md")
    s.splitRight()
    guard s.panes.count == 2, let left = v.tab("A.md", pane: 0), let right = v.tab("A.md", pane: 1) else {
        expect(false, "setup: A in both panes"); return
    }
    func expectBoth(_ what: String, dirty: Bool, conflict: String? = nil, missing: Bool = false) {
        for (side, tab) in [("left", left), ("right", right)] {
            expectEqual(tab.isDirty, dirty, "\(what): the \(side) pane's unsaved mark")
            expectEqual(tab.externalConflict, conflict, "\(what): the \(side) pane's conflict")
            expectEqual(tab.missingOnDisk, missing, "\(what): the \(side) pane's missing flag")
        }
        expectEqual(s.isDirty, dirty, "\(what): the open note's unsaved mark")
        expectEqual(s.externalConflict, conflict, "\(what): the open note's conflict")
        expectEqual(s.missingOnDisk, missing, "\(what): the open note's missing flag")
    }

    s.activeText = "v2"
    expectBoth("typed", dirty: true)
    expect(s.flushPendingSave(), "saved")
    expectBoth("saved", dirty: false)

    s.activeText = "v3"
    v.waitForAutosave()
    expectEqual(v.read("A.md"), "v3", "autosaved")
    expectBoth("autosaved", dirty: false)

    // The other pane may be the one showing it when an autosave fails.
    v.lock("A.md", true)
    s.activeText = "v4"
    v.waitForAutosave()
    expectBoth("a failed autosave", dirty: true)
    expect(s.notice != nil, "is reported")
    s.notice = nil
    v.lock("A.md", false)
    s.focusPane(s.panes[0].id)
    expectBoth("from the left pane", dirty: s.isDirty)
    expect(s.flushPendingSave(), "and saves once it can")
    expectEqual(v.read("A.md"), "v4", "with what was typed on the right")

    s.activeText = "mine"
    v.put("A.md", "theirs")
    expect(!s.flushPendingSave(), "a save finds the note changed on disk")
    expectBoth("in conflict", dirty: true, conflict: "theirs")
    s.focusPane(s.panes[1].id)
    expectBoth("in conflict, from the right pane", dirty: true, conflict: "theirs")
    s.resolveConflictKeepingMine()
    expectBoth("resolved keeping mine", dirty: false)
    expectEqual(v.read("A.md"), "mine", "on disk")

    s.activeText = "mine again"
    v.put("A.md", "theirs again")
    s.reloadTree()
    expectBoth("the watcher's conflict", dirty: true, conflict: "theirs again")
    s.resolveConflictReloadingDisk()
    expectBoth("resolved from disk", dirty: false)
    expectEqual(left.text, "theirs again", "in the left pane")
    expectEqual(right.text, "theirs again", "and the right")

    s.activeText = "unsaved"
    try? v.fm.removeItem(at: v.url("A.md"))
    s.reloadTree()
    expectBoth("removed on disk", dirty: true, missing: true)
    s.restoreMissingNote()
    expectBoth("saved again", dirty: false)
    expectEqual(v.read("A.md"), "unsaved", "back on disk")
}

/// Text that looks the same but is spelled in other code points (Hangul typed
/// composed over a decomposed file) is an edit like any other: unsaved until it
/// is written, and then saved — in every copy of the state.
func normalizedEditSaveChecks() {
    let nfd = "한지".decomposedStringWithCanonicalMapping, nfc = "한지".precomposedStringWithCanonicalMapping
    let v = ProbeVault("nfcsave", files: ["A.md": nfd])
    defer { v.cleanup() }
    let s = v.s
    v.open("A.md")
    func units(_ t: String?) -> [UInt16] { Array((t ?? "").utf16) }
    s.activeText = nfc
    expect(s.isDirty, "recomposed text is unsaved")
    expect(s.flushPendingSave(), "it saves")
    expect(!s.isDirty, "and is clean")
    expectEqual(units(v.read("A.md")), units(nfc), "with the new code points on disk")
    s.activeText = nfd
    v.waitForAutosave()
    expect(!s.isDirty, "autosaved, it is clean too")
    expectEqual(v.tab("A.md")?.isDirty, false, "in its tab as well")
    expectEqual(units(v.read("A.md")), units(nfd), "and on disk")
}

private extension ProbeVault {
    func lock(_ rel: String, _ on: Bool) { try? fm.setAttributes([.immutable: on], ofItemAtPath: url(rel).path) }

    /// Run the main loop until the pending edit's autosave has started and its
    /// result has been applied.
    func waitForAutosave() {
        let started = s.savedText
        let deadline = Date().addingTimeInterval(5)
        var began = false
        let watch = s.$savedText.dropFirst().sink { _ in began = true }
        defer { watch.cancel() }
        while (!began || s.hasSavesInFlight) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        expect(began && !s.hasSavesInFlight, "setup: the autosave over \(started) ran")
    }
}
