import Foundation
import AppCore
import MarkdownCore
import VaultKit

/// `hanji://` addresses, read and written.
func hanjiLinkChecks() {
    func link(_ s: String) -> HanjiLink? { URL(string: s).flatMap(HanjiLink.init) }
    expectEqual(link("hanji://open?path=Dir%2FNote.md"), HanjiLink(.open(note: "Dir/Note.md", place: nil)), "a note by path")
    expectEqual(link("HANJI://Open?note=My%20Note&heading=Two%20words&vault=Notes"),
                HanjiLink(.open(note: "My Note", place: .heading("Two words")), vault: "Notes"), "by name, at a heading, in a vault")
    expectEqual(link("hanji://open?path=A.md&line=12"), HanjiLink(.open(note: "A.md", place: .line(12))), "at a line")
    expectEqual(link("hanji://open?path=A.md&line=0"), HanjiLink(.open(note: "A.md", place: nil)), "there's no line 0")
    expectEqual(link("hanji://search?query=tag%3Ado%20%ED%95%9C%EA%B8%80"), HanjiLink(.search("tag:do 한글")), "a search")
    expectEqual(link("hanji://search?query=a+b%2Bc"), HanjiLink(.search("a b+c")), "spaces as +")
    expectEqual(link("hanji://changes"), HanjiLink(.changes), "other apps' changes")
    expectEqual(link("hanji:open?path=A.md"), HanjiLink(.open(note: "A.md", place: nil)), "without the slashes")
    for bad in ["hanji://", "hanji://open", "hanji://open?path=", "hanji://delete?path=A.md", "https://open?path=A.md", "hanji://search"] {
        expect(link(bad) == nil, "not an address: \(bad)")
    }
    for l in [HanjiLink(.open(note: "폴더/A & B #1+2%.md", place: .heading("a=b&c"))), HanjiLink(.open(note: "x", place: .line(3)), vault: "나의 볼트"),
              HanjiLink(.search("\"a b\" -c +d")), HanjiLink(.changes)] {
        expectEqual(HanjiLink(l.url), l, "comes back the same: \(l.url)")
    }
}

/// What following an address does in the app, and what it can't do.
func followLinkChecks() {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("hanji-links-\(UUID().uuidString)")
    let one = base.appendingPathComponent("One"), two = base.appendingPathComponent("Two"), stranger = base.appendingPathComponent("Stranger")
    defer { try? FileManager.default.removeItem(at: base) }
    for (url, text) in [(one.appendingPathComponent("A.md"), "# A\n\ntext\n## Part Two\nend\n"), (one.appendingPathComponent("Dir/B.md"), "b\n"),
                        (two.appendingPathComponent("C.md"), "c\n"), (stranger.appendingPathComponent("S.md"), "s\n"),
                        (base.appendingPathComponent("Out.md"), "out\n")] {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    let suite = "hanji.checks.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    defer { defaults.removePersistentDomain(forName: suite) }
    let s = AppState(defaults: defaults)
    expect(!s.follow(HanjiLink(.search("x"))), "nothing to search without a vault")
    expect(s.notice != nil, "and it says so"); s.notice = nil
    s.openVault(at: two, restoringWorkspace: false); s.openVault(at: one, restoringWorkspace: false)

    expect(s.follow(HanjiLink(.open(note: "Dir/B.md", place: nil))), "open by path")
    expectEqual(s.selectedFile?.name, "B.md", "it's showing")
    expect(s.follow(HanjiLink(.open(note: "a", place: .heading("part two")))), "by name, any case")
    expectEqual(s.selectedFile?.name, "A.md", "it's showing")
    expectEqual(s.pendingCursorOffset, 10, "at the heading")
    _ = s.follow(HanjiLink(.open(note: "A.md", place: .line(3))))
    expectEqual(s.pendingCursorOffset, 5, "at the line")
    _ = s.follow(HanjiLink(.open(note: "A.md", place: .line(999))))
    expectEqual(s.pendingCursorOffset, 26, "past the end: the last line")
    expect(s.follow(HanjiLink(.search("x"))), "searching is the window's to do")

    for bad in ["../Out.md", "/etc/hosts", "Dir/../../Out.md", "Nope.md", "Dir"] {
        let tabs = s.tabs.count
        expect(!s.follow(HanjiLink(.open(note: bad, place: nil))), "doesn't open \(bad)")
        expect(s.notice != nil && s.tabs.count == tabs && s.selectedFile?.name == "A.md", "says so, and changes nothing: \(bad)"); s.notice = nil
        expect(!FileManager.default.fileExists(atPath: one.appendingPathComponent("Nope.md").path), "and creates nothing")
    }
    expect(s.follow(HanjiLink(.open(note: "C", place: nil), vault: "two")), "in another vault Hanji knows, by name")
    expectEqual(s.vaultRoot?.lastPathComponent, "Two", "which opens")
    expect(s.follow(HanjiLink(.open(note: "A", place: nil), vault: one.path)), "by path")
    expect(!s.follow(HanjiLink(.open(note: "S", place: nil), vault: stranger.path)), "a folder never opened as a vault isn't opened by an address")
    expect(!s.follow(HanjiLink(.open(note: "S", place: nil), vault: "Stranger")), "nor by name")
    expectEqual(s.vaultRoot?.lastPathComponent, "One", "the vault stays"); s.notice = nil
    expect(s.follow(address: URL(string: "hanji://delete?path=A.md")!) == nil && s.notice != nil, "an address that means nothing says so"); s.notice = nil
    expect(s.follow(address: URL(string: "hanji://open?note=a")!) != nil, "one that does is followed")
    s.activeText = "typed\n"
    expect(s.follow(HanjiLink(.open(note: "C", place: nil), vault: "Two")), "with something typed")
    expectEqual(try? String(contentsOf: one.appendingPathComponent("A.md"), encoding: .utf8), "typed\n", "it's saved first")
}
