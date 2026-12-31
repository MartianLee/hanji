import Foundation
import AppCore
import MKSearchKit

/// Pinned tabs, as in Obsidian: a pinned tab can't be closed until it's
/// unpinned, and reopening the vault brings it back pinned (with the vault's
/// other tabs — see WorkspaceRestore).
func pinChecks() {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-pin-\(UUID().uuidString)")
    let other = fm.temporaryDirectory.appendingPathComponent("mk-pin-other-\(UUID().uuidString)")
    try? fm.createDirectory(at: vault.appendingPathComponent("Notes"), withIntermediateDirectories: true)
    try? fm.createDirectory(at: other, withIntermediateDirectories: true)
    defer {
        for v in [vault, other] {
            try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: v)); try? fm.removeItem(at: v)
        }
    }
    for name in ["A.md", "B.md", "C.md", "Notes/D.md"] {
        try? name.write(to: vault.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    let suite = "mk-pin-\(UUID().uuidString)"
    let s = AppState(defaults: UserDefaults(suiteName: suite)!)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    s.openVault(at: vault)
    func open(_ rel: String) { s.openNote(relativePath: rel, newTab: true) }
    func tab(_ name: String) -> OpenTab? { s.panes.flatMap(\.tabs).first { $0.file.name == name } }

    // Pinning, and what it does to closing.
    open("A.md"); open("B.md"); open("C.md")
    s.togglePin(tab("B.md")!.id)
    expect(tab("B.md")?.isPinned == true, "a tab can be pinned")
    s.closeTab(tab("B.md")!.id)
    expect(tab("B.md") != nil, "a pinned tab can't be closed (⌘W, the tab's close button)")
    s.togglePin(tab("B.md")!.id)
    s.closeTab(tab("B.md")!.id)
    expect(tab("B.md") == nil, "unpinned, it closes normally")

    // The vault remembers its tabs, in order, the pinned ones still pinned.
    open("Notes/D.md")
    s.toggleFavorite("A.md")
    expectEqual(s.recentNotes.first, "Notes/D.md", "recent notes track the last opened file")
    s.togglePin(tab("D.md")!.id)
    s.togglePin(tab("A.md")!.id)
    s.openVault(at: other)
    expect(s.favoriteNotes.isEmpty && s.recentNotes.isEmpty, "shortcuts belong to one vault")
    expect(s.tabs.isEmpty, "another vault starts without them")
    s.openVault(at: vault)
    expectEqual(s.tabs.map(\.file.name), ["A.md", "C.md", "D.md"], "reopening the vault restores its tabs, in order")
    expectEqual(s.tabs.filter(\.isPinned).map(\.file.name), ["A.md", "D.md"], "the pinned ones still pinned")
    expectEqual(s.selectedFile?.name, "D.md", "the note that was showing shows again")

    // A pinned note that's renamed stays pinned under its new name.
    _ = try? s.rename(vault.appendingPathComponent("A.md"), to: "Renamed")
    s.openVault(at: other); s.openVault(at: vault)
    expectEqual(s.tabs.map(\.file.name), ["Renamed.md", "C.md", "D.md"], "a rename carries the tab along")
    expectEqual(s.favoriteNotes, ["Renamed.md"], "favorite follows rename and relaunch")
    expect(s.recentNotes.contains("Renamed.md") && !s.recentNotes.contains("A.md"), "recents follow rename")
    expect(s.tabs.first?.isPinned == true, "and its pin")

    // One deleted from Hanji is dropped from the pins.
    s.delete(vault.appendingPathComponent("Renamed.md"))
    s.openVault(at: other); s.openVault(at: vault)
    expectEqual(s.tabs.map(\.file.name), ["C.md", "D.md"], "a deleted note is no longer restored")
    expect(s.favoriteNotes.isEmpty && !s.recentNotes.contains("Renamed.md"), "trash removes stale shortcuts")
    if case .trashed(_, let trashed)? = s.fileOperations.last { try? fm.removeItem(at: trashed) }

    // The pin travels with the tab to the other pane.
    open("C.md")
    s.moveTabToSide(tab("D.md")!.id, .right)
    expect(s.panes.count == 2 && s.panes[1].tabs.first?.isPinned == true, "moving a pinned tab keeps it pinned")
}
