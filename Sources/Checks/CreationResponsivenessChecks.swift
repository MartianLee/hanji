import Foundation
import AppCore
import MKSearchKit

/// Stop the actual filesystem operation at the point a cloud provider could
/// stall it. A regression to synchronous creation fails without hanging CI.
private final class SlowCreationFiles: FileManager, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    var pauseMove = false
    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        if pauseMove && srcURL.lastPathComponent == "한글 1.md" {
            guard !Thread.isMainThread else { throw CocoaError(.fileWriteUnknown) }
            entered.signal()
            guard resume.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        }
        try super.moveItem(at: srcURL, to: dstURL)
    }
    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        if Thread.isMainThread { throw CocoaError(.fileWriteUnknown) }
        entered.signal()
        guard resume.wait(timeout: .now() + 5) == .success else { throw CocoaError(.fileWriteUnknown) }
        try super.createDirectory(at: url, withIntermediateDirectories: createIntermediates, attributes: attributes)
    }
}

func creationResponsivenessChecks() {
    // An explicit scratch parent lets the same checks exercise an iCloud Drive folder.
    let parent = ProcessInfo.processInfo.environment["HANJI_CHECK_SCRATCH"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    } ?? FileManager.default.temporaryDirectory
    let root = parent.appendingPathComponent("hanji-create-\(UUID())")
    let sub = root.appendingPathComponent("Sub")
    let other = root.appendingPathComponent("Other")
    let empty = root.appendingPathComponent("Empty")
    let suite = "creation-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    let fm = SlowCreationFiles()
    let state = AppState(defaults: defaults, fileManager: fm)
    defer {
        defaults.removePersistentDomain(forName: suite)
        for vault in [root, other, empty] { try? FileManager.default.removeItem(at: SearchIndex.indexFileURL(forVault: vault)) }
        try? FileManager.default.removeItem(at: root)
    }
    func wait(_ done: () -> Bool) {
        let until = Date().addingTimeInterval(4)
        while !done() && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
    let original = sub.appendingPathComponent("한글.md")
    try? "original".write(to: original, atomically: true, encoding: .utf8)
    state.openVault(at: root)
    state.openNote(relativePath: "Sub/한글.md")
    var created: URL?
    state.createItem(inFolder: sub, name: "한글", directory: false) { created = $0 }
    expect(fm.entered.wait(timeout: .now() + 1) == .success, "filesystem work starts off main")
    var responsive = false
    DispatchQueue.main.async { responsive = true }
    wait { responsive }
    expect(responsive && state.creatingItem && created == nil, "UI remains responsive during slow creation")
    state.createItem(inFolder: sub, name: "duplicate", directory: false) { _ in expect(false, "duplicate creation") }
    fm.resume.signal()
    wait { !state.creatingItem }
    expectEqual(created?.lastPathComponent, "한글 1.md", "collision keeps original file")
    expectEqual(try? String(contentsOf: original, encoding: .utf8), "original", "existing bytes untouched")
    expectEqual(state.selectedFile?.url, created, "new note active")
    expectEqual(state.tabs.count, 2, "old tab remains open")
    expect(state.tree.first(where: { $0.name == "Sub" })?.children?.contains(where: { $0.url == created }) == true,
           "nested tree updated on completion")
    if let created {
        state.activeText = "pending edit"
        try? "[[한글 1]]".write(to: original, atomically: true, encoding: .utf8)
        fm.pauseMove = true
        var renamed: URL?
        state.relocate(created, .rename("Renamed")) { renamed = $0 }
        wait { fm.entered.wait(timeout: .now()) == .success }
        expect(state.relocating && renamed == nil, "rename suspended off main")
        responsive = false
        DispatchQueue.main.async { responsive = true }
        wait { responsive }
        expect(responsive && state.relocating, "main queue runs while move waits")
        state.openVault(at: other)
        expectEqual(state.vaultRoot, root, "vault remains stable during move")
        fm.resume.signal()
        wait { !state.relocating }
        expectEqual(renamed?.lastPathComponent, "Renamed.md", "rename succeeds")
        expectEqual(state.selectedFile?.url, renamed, "active tab follows rename")
        expectEqual(try? String(contentsOf: original, encoding: .utf8), "[[Renamed]]", "links updated")
        if let renamed {
            var moved: URL?
            state.relocate(renamed, .move(other)) { moved = $0 }
            wait { !state.relocating }
            let dest = other.appendingPathComponent("Renamed.md")
            expectEqual(moved?.path, dest.path, "move succeeds")
            expectEqual(state.selectedFile?.url.path, dest.path, "tab follows move")
            expectEqual(try? String(contentsOf: dest, encoding: .utf8), "pending edit", "save drains before rename")
            state.relocate(dest, .rename("bad/name"))
            wait { !state.relocating }
            expect(state.notice != nil && state.selectedFile?.url.path == dest.path, "failed rename preserves tab")
            state.notice = nil
        }
    }
    state.createItem(inFolder: nil, name: "../escape", directory: false) { _ in expect(false, "invalid name") }
    expect(state.notice != nil && !state.creatingItem, "reject traversal")
    state.notice = nil
    state.createItem(inFolder: nil, name: "Late", directory: false) { _ in expect(false, "stale completion") }
    expect(fm.entered.wait(timeout: .now() + 1) == .success, "second creation pending")
    state.openVault(at: empty)
    fm.resume.signal()
    wait { FileManager.default.fileExists(atPath: root.appendingPathComponent("Late.md").path) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    expect(state.tabs.isEmpty && state.tree.isEmpty && !state.creatingItem, "vault switch isolates old completion")
}
