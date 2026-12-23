import AppKit
import SwiftUI
import AppCore
import EditorEngine
import MKSearchKit

/// The panes of a split, wired to the editor the way ContentView's `paneView`
/// wires them: the active pane edits the live buffer, the other one shows a
/// snapshot, focusing an editor makes its pane the active one, and each
/// editor starts where its tab was left.
private struct SplitEditors: View {
    @ObservedObject var appState: AppState
    var body: some View {
        HStack(spacing: 0) {
            ForEach(appState.panes) { pane in
                let isActive = pane.id == appState.activePaneID
                if let tab = pane.tabs.first(where: { $0.id == pane.activeTabID }) {
                    MarkdownEditorView(
                        text: isActive ? $appState.activeText : .constant(tab.text), note: tab.buffer,
                        diskRevision: tab.buffer.diskRevision, beforeOthers: tab.buffer.beforeOthers,
                        cursorOffset: $appState.pendingCursorOffset,
                        onFocus: { appState.focusPane(pane.id) },
                        isLive: isActive,
                        onCaretMove: { appState.caretMoved(to: $0) },
                        isReading: tab.isReading,
                        jumpsToTop: isActive && appState.pendingJumpToTop,
                        jumpTopLine: isActive ? appState.pendingJumpTopLine : nil,
                        jumpTopDelta: isActive ? appState.pendingJumpTopDelta : 0,
                        onViewportTopChange: { appState.viewportMoved(top: $0, delta: $1, inTab: tab.id) },
                        startCaret: tab.position.caret, startTopLine: tab.position.top,
                        startTopDelta: tab.position.topDelta ?? 0)
                }
            }
        }
    }
}

/// A window showing `SplitEditors` for an AppState, and the left and right
/// editors in it (`panes: 1` — one pane, its editor as `left`).
private final class SplitHarness {
    let window: NSWindow
    let views: [NSTextView]

    init?(_ state: AppState, panes: Int = 2) {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 600),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: SplitEditors(appState: state))
        window.makeKeyAndOrderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        func find(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(find) }
        views = find(window.contentView!).sorted {
            $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
        }
        guard views.count == panes else { expect(false, "setup: \(panes) editor(s), found \(views.count)"); return nil }
    }

    var left: NSTextView { views[0] }
    var right: NSTextView { views[1] }

    func pump(_ t: Double = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    /// A pane that has never been the active one may not be laid out for real
    /// yet (a reader scrolling it would lay it out as they go): lay it out, and
    /// make the view as tall as that, as the editor's own layOutNote does.
    func frame(of offset: Int, in tv: NSTextView) -> NSRect? {
        guard let tlm = tv.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
        tlm.ensureLayout(for: tlm.documentRange)
        let height = tlm.usageBoundsForTextContainer.maxY + tv.textContainerInset.height * 2
        if tv.frame.height < height { tv.setFrameSize(NSSize(width: tv.frame.width, height: height)) }
        guard let loc = tcs.location(tcs.documentRange.location, offsetBy: offset),
              let frag = tlm.textLayoutFragment(for: loc) else { return nil }
        return frag.layoutFragmentFrame.offsetBy(dx: tv.textContainerOrigin.x, dy: tv.textContainerOrigin.y)
    }

    /// Whether the line `offset` is in is drawn on a green ground, past its text.
    func isGreen(besideLineOf offset: Int, in tv: NSTextView) -> Bool {
        guard let line = frame(of: offset, in: tv) else { return false }
        let spot = NSRect(x: tv.bounds.maxX - 60, y: line.midY - 2, width: 4, height: 4)
        guard let rep = tv.bitmapImageRepForCachingDisplay(in: spot) else { return false }
        tv.cacheDisplay(in: spot, to: rep)
        guard let c = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
        return c.greenComponent > c.redComponent + 0.03 && c.greenComponent > c.blueComponent + 0.02
    }

    func scroll(_ tv: NSTextView, toLineOf offset: Int) {
        guard let f = frame(of: offset, in: tv) else { return }
        tv.scroll(NSPoint(x: 0, y: f.minY))
        pump()
    }

    /// Where the line at the top of `tv`'s view starts.
    func topLine(_ tv: NSTextView) -> Int? {
        guard let tlm = tv.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
        let y = tv.visibleRect.minY - tv.textContainerOrigin.y
        guard let frag = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y) + 1)) else { return nil }
        return tcs.offset(from: tcs.documentRange.location, to: frag.rangeInElement.location)
    }

    func click(_ tv: NSTextView, atLineOf offset: Int) {
        guard let f = frame(of: offset, in: tv) else { expect(false, "no line to click"); return }
        let p = tv.convert(NSPoint(x: f.minX + 30, y: f.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        // What a key window does with a press: the view under it becomes first
        // responder, then gets the event. (This process can't make its window
        // key, and a window that isn't treats a click as one to activate it.)
        // The text view tracks the press until the release, which it takes from the queue.
        NSApp.postEvent(event(.leftMouseUp), atStart: false)
        window.makeFirstResponder(tv)
        tv.mouseDown(with: event(.leftMouseDown))
        pump()
    }

    func type(_ chars: String) {
        window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: chars,
                                          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: 6)!)
        pump()
    }
}

/// A vault holding a long note per name ("## Name 0" … "## Name 199", each
/// with a line of text under it), and the notes' text.
private func longNoteVault(_ tag: String, _ names: [String: String]) -> (URL, [String: String]) {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-\(tag)-\(UUID().uuidString)")
    try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
    var texts: [String: String] = [:]
    for (file, heading) in names {
        let text = (0..<200).map { "## \(heading) \($0)\ntext under \($0)\n" }.joined()
        try? text.write(to: vault.appendingPathComponent(file), atomically: true, encoding: .utf8)
        texts[file] = text
    }
    return (vault, texts)
}

private func offset(of line: String, in text: String) -> Int { (text as NSString).range(of: line + "\n").location }

/// Moving into the other pane of a split — a click anywhere in its text, or on
/// its tab — makes that pane the active one and leaves it where it was: the
/// scroll stays, a click puts the caret where it landed, and typing goes there.
/// (It used to jump the pane to its top with the caret at the start, so the
/// only way across without losing your place was not to cross at all.)
func paneFocusChecks() {
    let (vault, texts) = longNoteVault("panefocus", ["A.md": "Left", "B.md": "Right"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let (left, right) = (texts["A.md"]!, texts["B.md"]!)
    let suite = "mk-panefocus-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "A.md", newTab: true)
    s.openNote(relativePath: "B.md", newTab: true)
    s.moveTabToSide(s.activeTabID!, .right)            // [[A], [B]], the right pane active
    guard s.panes.count == 2 else { expect(false, "setup: two panes"); return }
    let leftPane = s.panes[0].id, rightPane = s.panes[1].id
    guard let h = SplitHarness(s) else { return }
    defer { h.window.close() }
    h.window.makeFirstResponder(h.right)
    h.pump()

    // The inactive left pane, scrolled down the note, gets a click in its text.
    let leftTop = offset(of: "## Left 100", in: left)
    let leftClicked = offset(of: "## Left 104", in: left)
    h.scroll(h.left, toLineOf: leftTop)
    expectEqual(h.topLine(h.left), leftTop, "setup: the left pane is scrolled to its line 100")
    var carets: [Int] = []
    let token = s.focusOffset.sink { carets.append($0) }
    defer { token.cancel() }
    h.click(h.left, atLineOf: leftClicked)
    h.pump(0.4)
    expectEqual(s.activePaneID, leftPane, "a click in the other pane's text makes it the active pane")
    expectEqual(h.topLine(h.left), leftTop, "and the pane stays where it was scrolled")
    let caret = h.left.selectedRange().location
    expect(caret >= leftClicked && caret <= leftClicked + "## Left 104".count,
           "the caret goes where the click landed (\(caret), line at \(leftClicked))")
    expect(h.window.firstResponder === h.left, "typing goes to the clicked pane")
    expectEqual(carets.last, caret, "the app knows where that pane's caret is (outline, Back)")

    // What's typed there lands in its note.
    h.type("Z")
    expect(s.activeText.contains("Z") && s.selectedFile?.name == "A.md", "a key typed after the click edits the left note")
    expect(!(s.panes[1].tabs.first?.text.contains("Z") ?? true), "and not the right one")

    // Back across by its tab (TabBarView: focus the pane, switch to the tab it shows).
    let rightTop = offset(of: "## Right 60", in: right)
    h.scroll(h.right, toLineOf: rightTop)
    s.focusPane(rightPane)
    if let shown = s.panes[1].activeTabID { s.switchTab(shown) }
    h.pump(0.4)
    expectEqual(s.activePaneID, rightPane, "its tab makes the right pane active")
    expectEqual(h.topLine(h.right), rightTop, "and it too stays where it was scrolled")
    expect(h.window.firstResponder === h.right, "typing follows to the right pane")
    expectEqual(carets.last, h.right.selectedRange().location, "and the app learns that pane's caret")
    expectEqual(h.topLine(h.left), leftTop, "the left pane, left behind, doesn't move either")
}

/// Reopening the vault brings both panes of a split back where they were: the
/// active pane through its jump, the other one through its editor's start
/// position (jumps only reach the active pane).
func workspaceRestoreEditorsChecks() {
    let (vault, texts) = longNoteVault("restore-editors", ["A.md": "Left", "B.md": "Right"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let (left, right) = (texts["A.md"]!, texts["B.md"]!)
    let suite = "mk-restore-editors-\(UUID().uuidString)"
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let leftTop = offset(of: "## Left 100", in: left), leftCaret = offset(of: "## Left 104", in: left) + 3
    let rightTop = offset(of: "## Right 60", in: right), rightCaret = offset(of: "## Right 62", in: right) + 4

    // The session before: what the editors would have reported as the reader worked.
    let before = AppState(defaults: UserDefaults(suiteName: suite)!)
    before.openVault(at: vault)
    before.openNote(relativePath: "A.md", newTab: true)
    before.openNote(relativePath: "B.md", newTab: true)
    before.moveTabToSide(before.activeTabID!, .right)
    before.caretMoved(to: rightCaret)
    before.viewportMoved(top: rightTop)
    before.focusPane(before.panes[0].id)
    before.caretMoved(to: leftCaret)
    before.viewportMoved(top: leftTop)
    _ = before.saveAllForClose()

    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    s.openVault(at: vault)
    guard s.panes.count == 2 else { expect(false, "the split comes back (\(s.panes.count) panes)"); return }
    guard let h = SplitHarness(s) else { return }
    defer { h.window.close() }
    h.pump(0.6)
    expectEqual(h.topLine(h.left), leftTop, "the active left pane is back at its line 100")
    expectEqual(h.left.selectedRange().location, leftCaret, "with its caret where it was")
    expectEqual(h.topLine(h.right), rightTop, "the right pane is back at its line 60")
    expectEqual(h.right.selectedRange().location, rightCaret, "with its caret where it was")
    expect(h.window.firstResponder !== h.right, "the inactive pane doesn't take the keyboard")
}

/// Clicking another tab and then back: the first tab comes back where it was
/// left — scrolled to the same line, the caret where it was — not at the top.
func tabSwitchKeepsPlaceChecks() {
    let (vault, texts) = longNoteVault("tabswitch", ["A.md": "Left", "B.md": "Right"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let (left, right) = (texts["A.md"]!, texts["B.md"]!)
    let suite = "mk-tabswitch-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "A.md", newTab: true)
    s.openNote(relativePath: "B.md", newTab: true)
    let (a, b) = (s.tabs[0].id, s.tabs[1].id)
    s.switchTab(a)
    guard let h = SplitHarness(s, panes: 1) else { return }
    defer { h.window.close() }
    let editor = h.left

    let aTop = offset(of: "## Left 100", in: left)
    h.scroll(editor, toLineOf: aTop)
    h.click(editor, atLineOf: offset(of: "## Left 104", in: left))
    let aCaret = editor.selectedRange().location
    h.pump(0.3)
    expectEqual(h.topLine(editor), aTop, "setup: A scrolled to its line 100")

    s.switchTab(b)                                   // TabBarView's click on B
    h.pump(0.5)
    expect(editor.string.hasPrefix("## Right 0"), "setup: B is showing")
    let bTop = offset(of: "## Right 40", in: right)
    h.scroll(editor, toLineOf: bTop)
    h.pump(0.3)

    s.switchTab(a)                                   // and back on A
    h.pump(0.5)
    expectEqual(h.topLine(editor), aTop, "A comes back at the line it was scrolled to, not the top")
    expectEqual(editor.selectedRange().location, aCaret, "with its caret where it was")
    s.switchTab(b)
    h.pump(0.5)
    expectEqual(h.topLine(editor), bTop, "and so does B")

    // Long paragraphs: the view comes back to the very point it was scrolled
    // to, not to the start of the paragraph at the top.
    try? proseNote("왼쪽").write(to: vault.appendingPathComponent("C.md"), atomically: true, encoding: .utf8)
    try? proseNote("오른쪽").write(to: vault.appendingPathComponent("D.md"), atomically: true, encoding: .utf8)
    s.openNote(relativePath: "C.md", newTab: true)
    let c = s.activeTabID!
    s.openNote(relativePath: "D.md", newTab: true)
    let d = s.activeTabID!
    for y in [2060.0, 2090.0, 2300.0] {
        s.switchTab(c)
        h.pump(0.5)
        _ = h.frame(of: 0, in: editor)
        editor.scroll(NSPoint(x: 0, y: y))
        h.pump(0.3)
        let y0 = editor.visibleRect.minY
        s.switchTab(d)
        h.pump(0.5)
        s.switchTab(c)
        h.pump(0.5)
        expectEqual(editor.visibleRect.minY, y0, "a tab scrolled into a long paragraph comes back to the same point (\(y))")
    }
}

/// Renaming the note in the right pane (its title, as InlineTitleView does)
/// leaves both panes where they were, and moving between panes and tabs
/// afterwards still keeps each one's place.
func renameKeepsPlaceChecks() {
    let (vault, texts) = longNoteVault("renameplace", ["A.md": "Left", "B.md": "Right", "C.md": "Other"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let right = texts["B.md"]!
    // The left note links to the right one, so the rename rewrites it on disk.
    let left = texts["A.md"]! + "See [[B]].\n"
    try? left.write(to: vault.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
    let suite = "mk-renameplace-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "A.md", newTab: true)
    s.openNote(relativePath: "C.md", newTab: true)
    s.moveTabToSide(s.activeTabID!, .right)            // [[A], [C]]
    s.openNote(relativePath: "B.md", newTab: true)     // [[A], [C, *B]], the right pane active
    guard s.panes.count == 2, s.panes[1].tabs.count == 2 else { expect(false, "setup: [[A], [C, B]]"); return }
    let leftPane = s.panes[0].id, rightPane = s.panes[1].id
    let (cTab, bTab) = (s.panes[1].tabs[0].id, s.panes[1].tabs[1].id)
    guard let h = SplitHarness(s) else { return }
    defer { h.window.close() }

    let leftTop = offset(of: "## Left 100", in: left), rightTop = offset(of: "## Right 60", in: right)
    h.click(h.left, atLineOf: leftTop)
    h.scroll(h.left, toLineOf: leftTop)
    h.click(h.right, atLineOf: rightTop)
    h.scroll(h.right, toLineOf: rightTop)
    h.pump(0.4)
    expectEqual(s.activePaneID, rightPane, "setup: the right pane active")
    expectEqual(h.topLine(h.left), leftTop, "setup: left at its line 100")
    expectEqual(h.topLine(h.right), rightTop, "setup: right at its line 60")

    _ = try? s.rename(vault.appendingPathComponent("B.md"), to: "B renamed")
    h.pump(2.5)                                         // the vault watcher sees A rewritten
    expect(s.panes[0].tabs[0].text.hasSuffix("See [[B renamed]].\n"), "setup: the link in the left note followed")
    expectEqual(s.selectedFile?.name, "B renamed.md", "setup: renamed")
    expectEqual(h.topLine(h.right), rightTop, "the renamed note stays where it was")
    expectEqual(h.topLine(h.left), leftTop, "and so does the other pane")

    for round in 1...2 {
        h.click(h.left, atLineOf: offset(of: "## Left 104", in: left))
        h.pump(0.4)
        expectEqual(s.activePaneID, leftPane, "round \(round): into the left pane")
        expectEqual(h.topLine(h.left), leftTop, "round \(round): the left pane stays where it was")
        h.click(h.right, atLineOf: offset(of: "## Right 64", in: right))
        h.pump(0.4)
        expectEqual(s.activePaneID, rightPane, "round \(round): into the right pane")
        expectEqual(h.topLine(h.right), rightTop, "round \(round): the renamed note stays where it was")
    }
    s.switchTab(cTab)
    h.pump(0.5)
    s.switchTab(bTab)
    h.pump(0.5)
    expectEqual(h.topLine(h.right), rightTop, "its tab, left and come back to, is where it was")
}

/// A note changed by another app while it's open: the view and the caret stay
/// with the lines they were on. (They used to go to the end of the note.)
func outsideEditKeepsPlaceChecks() {
    let (vault, texts) = longNoteVault("outside", ["A.md": "Left", "B.md": "Right"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let suite = "mk-outside-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "B.md", newTab: true)
    s.openNote(relativePath: "A.md", newTab: true)
    let (tb, ta) = (s.tabs[0].id, s.tabs[1].id)
    guard let h = SplitHarness(s, panes: 1) else { return }
    defer { h.window.close() }
    let tv = h.left
    /// Another app writes the note; wait for the editor to have it.
    func write(_ text: String, _ file: String, shown: Bool = true) {
        try? text.write(to: vault.appendingPathComponent(file), atomically: true, encoding: .utf8)
        let start = Date()
        while shown ? tv.string != text : s.tabs[0].text != text, Date().timeIntervalSince(start) < 10 { h.pump(0.05) }
        h.pump(0.5)
    }
    func check(_ text: String, _ why: String) {
        expectEqual(tv.string == text, true, "setup: \(why)")
        expectEqual(h.topLine(tv), offset(of: "## Left 100", in: text), "\(why): the view stays on its line")
        expectEqual(tv.selectedRange().location, offset(of: "## Left 104", in: text) + 3, "\(why): so does the caret")
        expectEqual(s.tabs[1].position.caret, tv.selectedRange().location, "\(why): and the tab knows")
    }
    var a = texts["A.md"]!
    h.scroll(tv, toLineOf: offset(of: "## Left 100", in: a))
    h.window.makeFirstResponder(tv)
    tv.setSelectedRange(NSRange(location: offset(of: "## Left 104", in: a) + 3, length: 0)); h.pump()
    a += "added at the end\n"; write(a, "A.md"); check(a, "added below")
    a = "# New heading\n\nand a paragraph\n\n" + a; write(a, "A.md"); check(a, "added above")
    a = a.replacingOccurrences(of: "text under 3\n", with: "") + "more\n"; write(a, "A.md"); check(a, "changed on both sides")

    s.toggleReading(ta); h.pump(0.6)
    h.scroll(tv, toLineOf: offset(of: "## Left 100", in: a))
    a = "One more line\n" + a; write(a, "A.md")
    expectEqual(h.topLine(tv), offset(of: "## Left 100", in: a), "reading: the view stays on its line")
    s.toggleReading(ta); h.pump(0.6)

    // A tab that isn't showing comes back to its line as well.
    var b = texts["B.md"]!
    s.switchTab(tb); h.pump(0.5)
    h.scroll(tv, toLineOf: offset(of: "## Right 60", in: b))
    h.click(tv, atLineOf: offset(of: "## Right 62", in: b)); h.pump(0.3)
    let into = tv.selectedRange().location - offset(of: "## Right 62", in: b)
    s.switchTab(ta); h.pump(0.5)
    b = "new first line\n" + b; write(b, "B.md", shown: false)
    s.switchTab(tb); h.pump(0.6)
    expectEqual(h.topLine(tv), offset(of: "## Right 60", in: b), "a background tab: the same line")
    expectEqual(tv.selectedRange().location, offset(of: "## Right 62", in: b) + into, "and caret")
}

/// The same note in both panes: typing in one leaves the other where it was.
func otherPaneKeepsPlaceChecks() {
    let (vault, texts) = longNoteVault("samenote", ["A.md": "Left"])
    defer { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault))
            try? FileManager.default.removeItem(at: vault) }
    let suite = "mk-samenote-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "A.md", newTab: true)
    s.splitRight()
    guard let h = SplitHarness(s) else { return }
    defer { h.window.close() }
    let a = texts["A.md"]!
    h.scroll(h.right, toLineOf: offset(of: "## Left 100", in: a))
    h.click(h.left, atLineOf: 0)
    h.left.setSelectedRange(NSRange(location: 0, length: 0))
    h.type("x"); h.type("y"); h.pump(0.5)
    expect(h.right.string.hasPrefix("xy"), "setup: typed in the left pane")
    expectEqual(h.topLine(h.right), offset(of: "## Left 100", in: h.right.string), "the right one stays on its line")
}

private let undoNotes = ("alpha one\n", "bravo two, a different note\n")

/// A vault of two notes, A and B, each in a tab, A showing.
private func undoScenario(_ body: (AppState, URL, UUID, UUID) -> Void) {
    let fm = FileManager.default
    let (a, b) = undoNotes
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-undo-\(UUID().uuidString)")
    try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)); try? fm.removeItem(at: vault) }
    try? a.write(to: vault.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
    try? b.write(to: vault.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)
    let suite = "mk-undo-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "A.md", newTab: true)
    s.openNote(relativePath: "B.md", newTab: true)
    let (ta, tb) = (s.tabs[0].id, s.tabs[1].id)
    s.switchTab(ta)
    body(s, vault, ta, tb)
}

/// ⌘Z only ever changes the note it's pressed in. One text view shows every
/// note of a pane in turn, and the typing history it kept followed it: undo
/// after a tab switch took the letters typed in one note out of another, and
/// autosave wrote that to disk.
func undoPerNoteChecks() {
    let (a, b) = undoNotes
    func disk(_ vault: URL, _ name: String) -> String {
        (try? String(contentsOf: vault.appendingPathComponent(name), encoding: .utf8)) ?? "unreadable"
    }
    /// ⌘Z / ⇧⌘Z as the Edit menu sends them: up the responder chain.
    func send(_ action: String, _ h: SplitHarness) {
        _ = h.window.firstResponder?.tryToPerform(Selector((action)), with: nil)
        h.pump()
    }
    func type(_ s: String, _ tv: NSTextView, _ h: SplitHarness) {
        h.window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        for c in s { h.type(String(c)) }
    }

    undoScenario { s, vault, ta, tb in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        type("xyz", h.left, h)
        expectEqual(h.left.string, "xyz" + a, "setup: typed in A")
        s.switchTab(tb); h.pump(0.5)
        expectEqual(h.left.undoManager?.canUndo, false, "nothing to undo in a note that wasn't edited")
        send("undo:", h)
        expectEqual(h.left.string, b, "undo in B leaves B alone")
        type("Q", h.left, h)
        s.switchTab(ta); h.pump(0.5)
        send("undo:", h)
        expectEqual(h.left.string, a, "back in A, undo takes A's typing back")
        expectEqual(s.activeText, a, "and the note follows")
        send("redo:", h)
        expectEqual(h.left.string, "xyz" + a, "redo puts it in again")
        s.switchTab(tb); h.pump(0.5)
        send("undo:", h)
        expectEqual(h.left.string, b, "B kept its own undo too")
        s.flushPendingSave(); h.pump(1.2)
        expectEqual(disk(vault, "A.md"), "xyz" + a, "A as it was left, on disk")
        expectEqual(disk(vault, "B.md"), b, "B as it was, on disk")
    }

    // Changed from outside, the note no longer has the text its history is about.
    undoScenario { s, _, ta, tb in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        type("xyz", h.left, h)
        s.switchTab(tb); h.pump(0.5)
        s.tabs[0].text = "new\n"               // a link rewrite, a reload from disk
        s.switchTab(ta); h.pump(0.5)
        send("undo:", h)
        expectEqual(h.left.string, "new\n", "undo doesn't apply old edits to a note changed while away")
        type("k", h.left, h)
        s.activeText = "shown note, replaced\n"; h.pump(0.5)
        send("undo:", h)
        expectEqual(h.left.string, "shown note, replaced\n", "nor to one changed while it's showing")
    }

    // Leaving in the middle of a syllable.
    undoScenario { s, _, ta, tb in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        type("xyz", h.left, h)
        h.left.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        h.left.didChangeText()                 // an input method reports each step
        h.pump()
        expectEqual(s.activeText, "xyz한" + a, "setup: composing")
        s.switchTab(tb); h.pump(0.5)
        expectEqual(h.left.string, b, "B shows as it is")
        expectEqual(s.activeText, b, "and nothing was written to it")
        s.switchTab(ta); h.pump(0.5)
        expectEqual(h.left.string, "xyz한" + a, "the syllable stayed in A")
        for _ in 0..<4 where h.left.undoManager?.canUndo == true { send("undo:", h) }
        expectEqual(h.left.string, a, "undo takes A back to where it started")
    }

    // Same letters, other code units: the undo reaches the note, not just the view.
    undoScenario { s, _, _, _ in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        h.window.makeFirstResponder(h.left)
        h.left.insertText("한", replacementRange: NSRange(location: 0, length: 0)); h.pump(0.1)
        h.left.breakUndoCoalescing()
        h.left.insertText("한".decomposedStringWithCanonicalMapping, replacementRange: NSRange(location: 0, length: 1)); h.pump(0.1)
        send("undo:", h)
        expectEqual(Array(h.left.string.utf16), Array(("한" + a).utf16), "setup: undone in the view")
        expectEqual(Array(s.activeText.utf16), Array(h.left.string.utf16), "the note holds what the view shows")
    }

    // Two panes: each undoes what was typed in it.
    undoScenario { s, _, ta, tb in
        s.moveTabToSide(tb, .right)
        guard let h = SplitHarness(s) else { return }
        defer { h.window.close() }
        h.click(h.left, atLineOf: 0)
        type("xyz", h.left, h)
        h.click(h.right, atLineOf: 0)
        send("undo:", h)
        expectEqual(h.left.string, "xyz" + a, "undo in the right pane leaves the left one alone")
        expectEqual(h.right.string, b, "and the right one, not edited, as it was")
    }
}

/// Any order of typing, deleting, composing, undoing and switching: an edit
/// shows up only in its own note, and undoing it all ends at the start.
func undoRandomChecks() {
    let (a, b) = undoNotes
    undoScenario { s, _, ta, tb in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        let tv = h.left
        h.window.makeFirstResponder(tv)
        var seed: UInt64 = 7
        func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
        var kept = [a, b], on = 0, log: [String] = []
        for _ in 0..<250 {
            let length = (tv.string as NSString).length
            let at = NSRange(location: pick(length + 1), length: 0)
            let step = pick(8)
            log.append("\(on):\(step)@\(at.location)")
            switch step {
            case 0, 1: tv.setSelectedRange(at); tv.insertText(["q", "새 줄\n", "**b**"][pick(3)], replacementRange: at)
            case 2: tv.setSelectedRange(at); tv.deleteBackward(nil)
            case 3:
                tv.setSelectedRange(at)
                for jamo in ["ㅎ", "하", "한"] {
                    tv.setMarkedText(jamo, selectedRange: NSRange(location: 1, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
                    tv.didChangeText()
                }
                if pick(2) == 0 { tv.insertText("한", replacementRange: tv.markedRange()) }   // else left composing
            case 4: if !tv.hasMarkedText(), tv.undoManager?.canUndo == true { tv.undoManager?.undo() }
            case 5: if !tv.hasMarkedText(), tv.undoManager?.canRedo == true { tv.undoManager?.redo() }
            default:
                h.pump(0.02)
                kept[on] = tv.string
                on = 1 - on
                s.switchTab(on == 0 ? ta : tb)
                h.pump(0.05)
                guard tv.string == kept[on] else {
                    expectEqual(tv.string, kept[on], "a note comes back as it was left: \(log.suffix(8))"); return
                }
            }
            h.pump(0.02)
            guard s.activeText == tv.string else {
                expectEqual(s.activeText, tv.string, "the note follows the view: \(log.suffix(8))"); return
            }
        }
        for (i, start) in [a, b].enumerated() {
            s.switchTab(i == 0 ? ta : tb); h.pump(0.1)
            var guardrail = 400
            while tv.undoManager?.canUndo == true, guardrail > 0 { tv.undoManager?.undo(); h.pump(0.01); guardrail -= 1 }
            expectEqual(tv.string, start, "undoing everything ends where note \(i) started")
        }
    }
}

/// What another app writes into an open note is an edit like any other: ⌘Z
/// takes it back, on disk as well, and what was typed before it stays undoable.
func outsideEditUndoChecks() {
    func disk(_ v: URL, _ n: String) -> String { (try? String(contentsOf: v.appendingPathComponent(n), encoding: .utf8)) ?? "?" }
    func tool(_ text: String, _ v: URL, _ n: String, _ h: SplitHarness, until: () -> Bool) {
        try? text.write(to: v.appendingPathComponent(n), atomically: true, encoding: .utf8)
        let start = Date()
        while !until(), Date().timeIntervalSince(start) < 10 { h.pump(0.05) }
        h.pump(0.3)
    }
    func type(_ s: String, _ tv: NSTextView, _ h: SplitHarness) {
        h.window.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: 0, length: 0))
        tv.insertText(s, replacementRange: tv.selectedRange()); h.pump(1.2)
    }
    let (a, b) = undoNotes
    undoScenario { s, vault, ta, tb in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        let tv = h.left
        type("mine ", tv, h)
        expectEqual(disk(vault, "A.md"), "mine " + a, "setup: saved")
        expect(s.placesChangedByOthers.isEmpty, "our own save is no one else's change")
        let theirs = "mine alpha ONE\nand a line of theirs\n"
        tool(theirs, vault, "A.md", h) { tv.string == theirs }
        expectEqual(tv.string, theirs, "setup: the tool's version is showing")
        expectEqual(s.placesChangedByOthers, [0..<35], "it says where")
        expectEqual(s.tabs[0].buffer.placesChanged, 1, "and in how many places")
        expectEqual(tv.undoManager?.undoMenuItemTitle, "Undo Change by Another App", "and what ⌘Z takes back")
        expect(h.isGreen(besideLineOf: 0, in: tv) && h.isGreen(besideLineOf: 20, in: tv), "the lines are marked on screen")
        tv.undoManager?.undo(); h.pump(1.2)
        expectEqual(tv.string, "mine " + a, "⌘Z takes the tool's change back")
        expectEqual(disk(vault, "A.md"), "mine " + a, "on disk too")
        expect(s.placesChangedByOthers.isEmpty, "and there's nothing left to look at")
        expect(!h.isGreen(besideLineOf: 0, in: tv), "nor a mark")
        tv.undoManager?.redo(); h.pump(1.2)
        expectEqual(disk(vault, "A.md"), theirs, "⇧⌘Z puts it back")
        tv.undoManager?.undo(); h.pump(0.2); tv.undoManager?.undo(); h.pump(1.2)
        expectEqual(tv.string, a, "the typing before it is undone after it")

        // While another note is showing.
        type("again ", tv, h)
        s.switchTab(tb); h.pump(0.5)
        let away = "again alpha one\nwritten while away\n"
        tool(away, vault, "A.md", h) { s.tabs[0].text == away }
        expect(s.placesChangedByOthers.isEmpty, "the note showing wasn't changed")
        s.switchTab(ta); h.pump(0.5)
        expectEqual(tv.string, away, "setup: back")
        expectEqual(s.placesChangedByOthers.count, 1, "back in it, it says so")
        s.dismissChangesByOthers(); h.pump(0.2)
        expect(s.placesChangedByOthers.isEmpty, "until dismissed")
        tv.undoManager?.undo(); h.pump(0.3)
        expectEqual(tv.string, "again " + a, "a change made while away is undone")
        tv.undoManager?.undo(); h.pump(0.3)
        expectEqual(tv.string, a, "and then what was typed")
        s.switchTab(tb); h.pump(0.5)
        expectEqual(tv.string, b, "the other note is as it was")
    }
    // A conflict settled for the version on disk: the edits are a ⌘Z away.
    undoScenario { s, vault, _, _ in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        let tv = h.left
        h.window.makeFirstResponder(tv)
        tv.insertText("unsaved ", replacementRange: NSRange(location: 0, length: 0))
        tool("theirs\n", vault, "A.md", h) { s.externalConflict != nil }
        expect(s.externalConflict != nil, "setup: a conflict")
        s.resolveConflictReloadingDisk(); h.pump(0.4)
        expectEqual(tv.string, "theirs\n", "setup: reloaded")
        tv.undoManager?.undo(); h.pump(0.3)
        expectEqual(tv.string, "unsaved " + a, "⌘Z brings the edits back")
    }
    // Hanji's own change to the file: undoable, but nothing to be told about.
    undoScenario { s, _, _, _ in
        guard let h = SplitHarness(s, panes: 1) else { return }
        defer { h.window.close() }
        _ = s.replaceInVault(find: "alpha", with: "ALPHA", caseSensitive: true); h.pump(1)
        expectEqual(h.left.string, "ALPHA one\n", "setup: replaced")
        expect(s.placesChangedByOthers.isEmpty, "our own replace isn't another app's")
        h.left.undoManager?.undo(); h.pump(0.3)
        expectEqual(h.left.string, a, "and is undone in the note")
    }
}
