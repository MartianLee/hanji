import AppKit
import SwiftUI
import AppCore
import EditorEngine
import ExtensionSDK
import MarkdownCore
import MKSearchKit
import PeriodicNotesPlugin
import WordCountPlugin
import OutlinePlugin
import BacklinksPlugin

/// `[text](https://…)` in a note: where it is, and the address it opens.
func webLinkChecks() {
    func urls(_ s: String) -> [String] { WebLinks.links(in: s).map(\.url.absoluteString) }
    let note = "See [the site](https://a.b/c?d=1#e) now"
    let found = WebLinks.links(in: note)
    expectEqual(found.map(\.url.absoluteString), ["https://a.b/c?d=1#e"], "a web link, its query and fragment kept")
    expectEqual(found.map(\.range), [4..<35], "the whole link is clickable, UTF-16")
    expectEqual(urls("[a](http://x.y) and [b](mailto:me@x.y)"), ["http://x.y", "mailto:me@x.y"], "http and mail too")
    expectEqual(urls("[w](https://en.wikipedia.org/wiki/Paper_(bag)) x"), ["https://en.wikipedia.org/wiki/Paper_(bag)"],
                "parentheses inside the address belong to it")
    expectEqual(urls("[t](https://a.b \"A title\")"), ["https://a.b"], "a title isn't part of the address")
    expectEqual(urls("[한지](https://ko.wikipedia.org/wiki/한지)"), ["https://ko.wikipedia.org/wiki/%ED%95%9C%EC%A7%80"],
                "a Korean address is encoded")
    expectEqual(urls("[한지](https://ko.wikipedia.org/wiki/%ED%95%9C%EC%A7%80)"), ["https://ko.wikipedia.org/wiki/%ED%95%9C%EC%A7%80"],
                "an encoded one isn't encoded twice")
    expectEqual(urls("[n](Plan.md) [[Plan]] ![i](https://a.b/i.png) [h](#part)"), [], "notes, images and headings aren't web links")
    expectEqual(urls("[f](file:///etc/hosts) [j](javascript:alert(1)) [s](ssh://x)"), [], "a note can't launch other schemes")
    expectEqual(urls("`[a](https://a.b)`\n```\n[a](https://a.b)\n```\n[c](https://c.d)"), ["https://c.d"], "code holds no links")
    expectEqual(urls("[a](https://a.b"), [], "an unfinished link isn't one")

    let start = Date()
    _ = WebLinks.links(in: String(repeating: "[[", count: 20_000) + String(repeating: "](https://a", count: 5_000))
    expect(Date().timeIntervalSince(start) < 1, "a line of broken links stays fast")
}

/// Clicking a web link hands its address over; a note link still goes to the note.
func editorWebLinkClickChecks() {
    var text = "[site](https://a.b/c) and [[Plan]]"
    var opened: [String] = [], notes: [String] = []
    for reading in [false, true] {
        opened = []; notes = []
        let view = MarkdownEditorView(text: Binding(get: { text }, set: { text = $0 }),
                                      onOpenLink: { notes.append($0) }, onOpenURL: { opened.append($0.absoluteString) },
                                      isReading: reading)
        let coordinator = view.makeCoordinator()
        let textView = NSTextView()
        textView.delegate = coordinator
        textView.string = text
        coordinator.textView = textView
        coordinator.sync(with: view)
        expect(coordinator.handleClick(at: 2), "reading \(reading): the click is handled")
        expectEqual(opened, ["https://a.b/c"], "reading \(reading): and opens the address")
        expect(coordinator.handleClick(at: 29), "reading \(reading): a wikilink click is handled")
        expectEqual(notes, ["Plan"], "reading \(reading): and opens the note")
        expectEqual(opened.count, 1, "reading \(reading): not a web page")
    }
}

/// A title that can't be used says why, instead of quietly going back.
func titleRenameFailureChecks() {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-title-\(UUID().uuidString)")
    try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)); try? fm.removeItem(at: vault) }
    for name in ["Plan", "Materials"] {
        try? name.write(to: vault.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
    }
    let suite = "mk-title-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    s.openNote(relativePath: "Plan.md")
    let plan = vault.appendingPathComponent("Plan.md")

    s.renameFromTitle(plan, to: "Materials")
    expect(s.notice?.title.contains("rename") == true, "a taken name is reported (\(s.notice?.title ?? "nothing"))")
    expect(s.notice?.message.contains("Materials.md") == true, "naming the note that has it")
    expectEqual(s.selectedFile?.name, "Plan.md", "and the note keeps its name")
    s.notice = nil
    s.renameFromTitle(plan, to: "a/b")
    expect(s.notice != nil, "so is a name that can't be used")
    s.notice = nil
    s.renameFromTitle(plan, to: "Schedule")
    expect(s.notice == nil, "a rename that works says nothing")
    expectEqual(s.selectedFile?.name, "Schedule.md", "and renames the note")
}

/// Settings ▸ Journal: a period that's off can be switched on again.
func periodicSettingsSwitchChecks() {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-journal-\(UUID().uuidString)")
    let dir = vault.appendingPathComponent(".obsidian/plugins/periodic-notes")
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)); try? fm.removeItem(at: vault) }
    try? "{ \"daily\": { \"enabled\": false, \"folder\": \"Daily\", \"format\": \"YYYY-MM-DD\" } }"
        .write(to: dir.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
    let suite = "mk-journal-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let s = AppState(defaults: defaults)
    s.openVault(at: vault)
    let pm = PluginManager(defaults: defaults)
    let host = Host(appState: s, pluginManager: pm)
    pm.activate([PeriodicNotesPlugin()], host: host)
    guard let pane = pm.settingsPanes.first else { expect(false, "a Journal pane"); return }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 1400), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: pane.makeView())
    defer { window.close() }
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    func all<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }
    let top = { (v: NSView) in v.convert(v.bounds, to: nil).midY }
    // The switches are the checkbox-sized buttons (SwiftUI draws their label itself).
    let boxes = all(NSButton.self, in: window.contentView).filter { $0.bounds.width < 30 }.sorted { top($0) > top($1) }
    guard let daily = boxes.first else { expect(false, "the Daily switch is found (\(boxes.count))"); return }
    expectEqual(daily.state, .off, "Daily is off, as its config says")
    expect(daily.isEnabled, "and its switch can still be used")
    let fields = all(NSTextField.self, in: window.contentView).sorted { top($0) > top($1) }
    expectEqual(fields.prefix(4).map(\.isEnabled), [false, false, false, true],
                "Daily's three fields can't, while it's off; Weekly's can")
}

/// First-party plugins have proper names in Settings ▸ Plugins.
func pluginNameChecks() {
    expectEqual(WordCountPlugin.displayName, "Word Count", "Word Count")
    expectEqual(OutlinePlugin.displayName, "Outline", "Outline")
    expectEqual(BacklinksPlugin.displayName, "Backlinks", "Backlinks")
}
