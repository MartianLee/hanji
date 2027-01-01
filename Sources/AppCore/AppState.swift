import Foundation
import Combine
import AppKit
import VaultKit
import MKSearchKit
import MarkdownCore

public final class AppState: ObservableObject {
    @Published public var vaultRoot: URL?
    @Published public var files: [MarkdownFile] = []
    @Published public var selectedFile: MarkdownFile? {
        didSet {
            guard let file = selectedFile, file.url != oldValue?.url else { return }
            let path = relativePath(of: file.url)
            recentNotes = [path] + recentNotes.filter { $0 != path }.prefix(9)
            persistShortcuts()
        }
    }
    @Published public private(set) var favoriteNotes: [String] = []
    @Published public private(set) var recentNotes: [String] = []

    public func toggleFavorite(_ path: String) {
        if favoriteNotes.contains(path) { favoriteNotes.removeAll { $0 == path } }
        else { favoriteNotes.append(path) }
        persistShortcuts()
    }

    public func openShortcut(_ path: String) {
        guard let file = files.first(where: { relativePath(of: $0.url) == path }) else {
            removeShortcuts(at: path)
            notice = Notice(title: "Note unavailable", message: "Removed the missing shortcut for " + path)
            return
        }
        open(file)
    }

    private func removeShortcuts(at path: String) {
        favoriteNotes.removeAll { $0 == path || $0.hasPrefix(path + "/") }
        recentNotes.removeAll { $0 == path || $0.hasPrefix(path + "/") }
        persistShortcuts()
    }

    private func persistShortcuts() {
        guard let root = vaultRoot else { return }
        defaults.set([favoriteNotes, recentNotes], forKey: Self.workspaceKey(root) + ".shortcuts")
    }

    private func moveShortcuts(from old: URL, to new: URL) {
        let source = relativePath(of: old), destination = relativePath(of: new)
        func updated(_ paths: [String]) -> [String] {
            var seen = Set<String>()
            return paths.map { path in
                path == source || path.hasPrefix(source + "/")
                    ? destination + String(path.dropFirst(source.count)) : path
            }.filter { seen.insert($0).inserted }
        }
        favoriteNotes = updated(favoriteNotes)
        recentNotes = updated(recentNotes)
        persistShortcuts()
    }
    // The open note's working fields. They mirror its NoteBuffer — shared with
    // any other tab on the same note — and write straight through to it.
    @Published public var activeText: String = "" {
        didSet {
            guard let note = liveBuffer else { return }
            note.text = activeText
            // Undone, or put back by hand: nothing of theirs is left to look at.
            if let before = note.beforeOthers, (before as NSString).isEqual(to: activeText) { note.beforeOthers = nil }
        }
    }
    /// Disk baseline of the open note; the buffer is dirty when it differs.
    @Published public var savedText: String = "" { didSet { liveBuffer?.savedText = savedText } }
    /// External (on-disk) version of the open note awaiting conflict resolution.
    @Published public var externalConflict: String? = nil {
        didSet { liveBuffer?.externalConflict = externalConflict }
    }
    /// Something the user needs to know about — a note that couldn't be opened or
    /// saved, a close that would lose work. The UI shows it as an alert and clears it.
    public struct Notice: Equatable {
        public let title: String
        public let message: String
    }
    @Published public var notice: Notice? = nil
    /// Code units compared (NSString), not Unicode equivalence (String `!=`):
    /// asked on every update of the tab bar and the Save menu, and a note's
    /// bytes are what autosave writes.
    public var isDirty: Bool { !(activeText as NSString).isEqual(to: savedText) }
    /// The open note's file vanished while it had unsaved edits (see `reconcileTabs`).
    @Published public private(set) var missingOnDisk = false {
        didSet { liveBuffer?.missingOnDisk = missingOnDisk }
    }
    @Published public var recentVaults: [URL] = []
    /// A caret jump for the live editor. Setting it (or clearing it) drops the
    /// previous jump's placement below: a jump that wants one sets it after —
    /// a search hit set right after opening a note mustn't be scrolled to the
    /// line the note had at the top.
    @Published public var pendingCursorOffset: Int? {
        didSet { pendingJumpToTop = false; pendingJumpTopLine = nil; pendingJumpTopDelta = 0 }
    }
    /// The pending jump puts its line at the top of the editor (an outline
    /// click), not merely in view. Cleared with the jump.
    @Published public var pendingJumpToTop = false
    /// The pending jump puts the wrapped line starting at this offset at the
    /// top, `pendingJumpTopDelta` points into it (a tab shown again, where it
    /// was left), with the caret wherever the jump puts it.
    @Published public var pendingJumpTopLine: Int?
    @Published public var pendingJumpTopDelta: Double = 0
    @Published public var tree: [FileNode] = []
    /// Sidebar sort order; persisted, applies on the next (immediate) reload.
    @Published public var treeSort: TreeSort = .nameAsc {
        didSet {
            defaults.set(treeSort.rawValue, forKey: Self.treeSortKey)
            reloadTree()
        }
    }

    /// Editor base font size (Settings ▸ Appearance ▸ Font size); persisted.
    @Published public var fontSize: Double = AppState.defaultFontSize {
        didSet { defaults.set(fontSize, forKey: Self.fontSizeKey) }
    }
    /// Light, dark, or whatever the system uses (Settings ▸ Appearance ▸ Theme).
    @Published public var theme: AppearanceTheme = .system {
        didSet { defaults.set(theme.rawValue, forKey: Self.themeKey) }
    }
    /// Body line height as a multiple of the font's (Settings ▸ Appearance).
    @Published public var lineHeight: Double = AppState.defaultLineHeight {
        didSet { defaults.set(lineHeight, forKey: Self.lineHeightKey) }
    }
    public static let defaultFontSize = 16.0
    public static let defaultLineHeight = 1.6
    public static let lineHeightRange = 1.2...1.8
    /// Keep the text in a centred column (Settings ▸ Appearance), like Obsidian's
    /// "Readable line length"; off shows today's full width.
    @Published public var readableLineLength = true {
        didSet { defaults.set(readableLineLength, forKey: Self.readableKey) }
    }
    /// Editor fonts (Settings ▸ Appearance), as `EditorFonts` choices: "" is the
    /// system's (San Francisco / SF Mono), otherwise a family name.
    @Published public var textFont = "" {
        didSet { defaults.set(textFont, forKey: Self.textFontKey) }
    }
    @Published public var codeFont = "" {
        didSet { defaults.set(codeFont, forKey: Self.codeFontKey) }
    }
    /// The column width readable line length keeps.
    public static let readableLineWidth: Double = 700
    @Published public private(set) var panes: [Pane] = [Pane()]
    @Published public var activePaneID: UUID?
    public var activePane: Pane? { panes.first { $0.id == activePaneID } ?? panes.first }
    public var isSplit: Bool { panes.count > 1 }
    /// Active pane's tabs / active tab (proxies; views re-render via objectWillChange).
    public var tabs: [OpenTab] { activePane?.tabs ?? [] }
    public var activeTabID: UUID? { activePane?.activeTabID }
    /// The buffer the working fields mirror: the active pane's active tab's.
    private var liveBuffer: NoteBuffer? {
        activePane.flatMap { pane in pane.tabs.first { $0.id == pane.activeTabID }?.buffer }
    }
    public let rendererRegistry = DefaultRendererRegistry()

    private var vault: Vault?
    private var vaultSession = UUID()
    @Published public private(set) var relocating = false
    private let fileQueue = DispatchQueue(label: "io.hanji.files", qos: .userInitiated)
    private let dropQueue = DispatchQueue(label: "io.hanji.drop", qos: .userInitiated)
    @Published public private(set) var creatingItem = false
    private var watcher: VaultWatcher?
    private var autosaveCancellable: AnyCancellable?
    private var workspaceCancellable: AnyCancellable?
    private let autosaveInterval: TimeInterval
    public private(set) var searchIndex: SearchIndex?
    /// The vault's earlier versions of its notes; nil when none are kept.
    public var history: NoteHistory? { recorder?.history }
    private var recorder: HistoryRecorder?
    private let historyFolder: URL?
    /// Bumps whenever a background reindex completes (search panel refresh hook).
    @Published public private(set) var searchIndexUpdatedAt = Date()
    private let reindexing = LatestWork(queue: DispatchQueue(label: "io.hanji.searchindex", qos: .utility))
    private let diskReads = DispatchQueue(label: "io.hanji.changedNotes", qos: .userInitiated)
    private let listing = LatestWork(queue: DispatchQueue(label: "io.hanji.listing", qos: .userInitiated))
    /// Counts the listings made on the main thread: one made in the background
    /// is dropped when a newer one was made here meanwhile.
    private var listingsMade = 0
    /// Writes the open notes' buffers, and keeps their saved text and conflicts.
    private lazy var saves = SaveCoordinator(openNotes: { [weak self] in self?.openBuffers() ?? [] })
    /// Whether an autosave is still on its way to disk.
    public var hasSavesInFlight: Bool { saves.hasSavesInFlight }
    private let defaults: UserDefaults
    private let fm: FileManager
    private static let recentsKey = "io.hanji.recentVaults"
    private static let treeSortKey = "io.hanji.treeSort"
    private static let fontSizeKey = "io.hanji.fontSize"
    private static let themeKey = "io.hanji.theme"
    private static let lineHeightKey = "io.hanji.lineHeight"
    private static let readableKey = "io.hanji.readableLineLength"
    private static let textFontKey = "io.hanji.textFont"
    private static let codeFontKey = "io.hanji.codeFont"
    private static func readingKey(_ root: URL) -> String { "io.hanji.reading.\(root.standardizedFileURL.path)" }
    private static func pinsKey(_ root: URL) -> String { "io.hanji.pinned.\(root.standardizedFileURL.path)" }
    private static func workspaceKey(_ root: URL) -> String { "io.hanji.workspace.\(root.standardizedFileURL.path)" }

    /// `historyFolder`: where earlier versions of notes are kept (nil: they aren't).
    public init(defaults: UserDefaults = .standard, autosaveInterval: TimeInterval = 0.8,
                fileManager: FileManager = .default, historyFolder: URL? = nil) {
        self.historyFolder = historyFolder
        self.defaults = defaults
        fm = fileManager
        self.autosaveInterval = autosaveInterval
        let paths = (defaults.array(forKey: Self.recentsKey) as? [String]) ?? []
        recentVaults = paths.map { URL(fileURLWithPath: $0) }
        if let raw = defaults.string(forKey: Self.treeSortKey), let sort = TreeSort(rawValue: raw) {
            treeSort = sort
        }
        let storedSize = defaults.double(forKey: Self.fontSizeKey)
        if storedSize >= 10 && storedSize <= 30 { fontSize = storedSize }
        if let raw = defaults.string(forKey: Self.themeKey), let t = AppearanceTheme(rawValue: raw) { theme = t }
        let storedLineHeight = defaults.double(forKey: Self.lineHeightKey)
        if Self.lineHeightRange.contains(storedLineHeight) { lineHeight = storedLineHeight }
        readableLineLength = defaults.object(forKey: Self.readableKey) as? Bool ?? true
        textFont = defaults.string(forKey: Self.textFontKey) ?? ""
        codeFont = defaults.string(forKey: Self.codeFontKey) ?? ""
        activePaneID = panes.first?.id
        saves.onChange = { [weak self] in self?.refreshLive() }
        saves.onWritten = { [weak self] in self?.scheduleReindex() }
        saves.onFailure = { [weak self] file, error in self?.reportSaveFailure(file, error) }
        autosaveCancellable = $activeText
            .debounce(for: .seconds(autosaveInterval), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.relocating, let vault = self.vault, let note = self.liveBuffer else { return }
                self.saves.autosave(note, in: vault)
            }
        // The workspace is also written on quit; this keeps a crash from losing
        // more than the last second of tab changes.
        workspaceCancellable = objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.persistWorkspace() }
    }

    /// Open a vault, bringing back the tabs it had open when it was last closed
    /// (`restoringWorkspace: false` opens it with none — the test hook).
    public func openVault(at root: URL, restoringWorkspace: Bool = true) {
        guard !relocating else { return }
        // Don't lose edits when switching vaults: save everything, and stay put if
        // some note's edits can't be written yet.
        let unsaved = saveAllForClose()
        guard unsaved.isEmpty else {
            notice = Notice(title: "Unsaved changes",
                            message: "Hanji couldn\u{2019}t save \(Self.list(unsaved)) yet, so it kept this vault open. Resolve or save \(unsaved.count == 1 ? "it" : "them") first.")
            return
        }
        resignEditorFocus()                      // editors are torn down as panes reset (avoid teardown-time hang)
        let v = Vault(root: root, fileManager: fm)
        vaultSession = UUID()
        creatingItem = false
        vault = v
        vaultRoot = root
        let shortcuts = defaults.array(forKey: Self.workspaceKey(root) + ".shortcuts") as? [[String]]
        favoriteNotes = shortcuts?.first ?? []
        recentNotes = shortcuts?.dropFirst().first ?? []
        listingsMade += 1
        files = (try? v.markdownFiles()) ?? []
        tree = (try? v.tree(sort: treeSort)) ?? []
        panes = [Pane()]                         // first, so clearing the fields below
        activePaneID = panes[0].id               // can't write into the old vault's buffers
        selectedFile = nil
        activeText = ""
        savedText = ""
        externalConflict = nil
        missingOnDisk = false
        fileOperations = []                      // undo history belongs to the vault it came from
        addRecent(root)
        watcher?.stop()
        watcher = VaultWatcher(root: root, onPaths: { [weak self] paths in self?.reloadAfterDiskChange(paths) })
        searchIndex = try? SearchIndex(vaultRoot: root)
        recorder = historyFolder.flatMap { try? NoteHistory(vaultRoot: root, in: $0) }.map { HistoryRecorder($0, root: root) }
        searchIndex?.onNoteChange = recorder?.changed
        scheduleReindex()
        guard restoringWorkspace else { return }
        if !restoreWorkspace() { restorePins() }
    }

    /// Rebuild tree/files/index from disk, now: what our own file operations call,
    /// as they go on to use the result. Reconciles every open tab against disk.
    public func reloadTree() {
        guard let v = vault else { return }
        listingsMade += 1
        tree = (try? v.tree(sort: treeSort)) ?? []
        files = (try? v.markdownFiles()) ?? files
        reconcileTabs()
        scheduleReindex()
    }

    /// The same for the FS watcher, which fires after every save too: the vault is
    /// listed in the background, so typing doesn't wait for it in a large vault.
    private func reloadAfterDiskChange(_ paths: Set<String>?) {
        guard !relocating else { return }
        guard let v = vault else { return }
        refreshChangedNotes(in: v, paths: paths)
        scheduleReindex()
        let sort = treeSort, made = listingsMade
        listing.request { [weak self] in
            let tree = (try? v.tree(sort: sort)) ?? []
            let files = try? v.markdownFiles()
            DispatchQueue.main.async {
                guard let self, self.listingsMade == made else { return }
                self.tree = tree
                if let files { self.files = files }
            }
        }
    }

    /// FSEvents delivers absolute paths. Only read affected buffers, including
    /// descendants of a moved folder. Never touch mutable buffers off main.
    private func refreshChangedNotes(in vault: Vault, paths: Set<String>?) {
        let session = vaultSession
        let snapshots = openBuffers().map { ($0, $0.file, $0.savedText, $0.diskRevision) }
        guard !snapshots.isEmpty else { return }
        diskReads.async { [weak self] in
            let changed = paths.map { Set($0.map { URL(fileURLWithPath: $0, isDirectory: false).standardizedFileURL.path }) }
            for (buffer, file, baseline, revision) in snapshots {
                if let changed {
                    var url = file.url.resolvingSymlinksInPath().standardizedFileURL
                    var matches = changed.contains(file.url.standardizedFileURL.path)
                    while !matches && url.path != "/" && !url.path.isEmpty {
                        matches = changed.contains(url.path)
                        url.deleteLastPathComponent()
                    }
                    guard matches else { continue }
                }
                let text: String?
                do { text = try vault.read(file) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { text = nil }
                catch { continue }  // offline or denied is not deletion
                let byOthers = text.map { !OwnWrites.shared.wrote($0, to: file.url) } ?? false
                DispatchQueue.main.async {
                    guard let self, !self.relocating, self.vaultSession == session, buffer.file == file,
                          self.openBuffers().contains(where: { $0 === buffer }) else { return }
                    guard buffer.diskRevision == revision,
                          (buffer.savedText as NSString).isEqual(to: baseline) else {
                        // A save or an earlier external edit landed during this read.
                        // Recheck just this file so the last external write isn't lost.
                        self.refreshChangedNotes(in: vault, paths: [file.url.path])
                        return
                    }
                    if let text {
                        buffer.missingOnDisk = false
                        let before = buffer.text
                        self.saves.diskHolds(text, for: buffer, byOthers: byOthers)
                        self.keepPlaces(in: buffer, from: before)
                    } else if buffer.isDirty || buffer.externalConflict != nil || self.saves.hasSavesInFlight {
                        buffer.missingOnDisk = true
                    } else {
                        self.closeTabs(of: buffer)
                    }
                    self.refreshLive()
                    self.dedupeTabs()
                    for pane in Array(self.panes) { self.closePaneIfEmpty(pane) }
                }
            }
        }
    }

    /// Reconcile every open note against disk after an FS change, once per note
    /// (its buffer), not per tab. A note whose file vanished closes if it was
    /// clean; with unsaved edits it stays open, flagged `missingOnDisk`, until the
    /// user saves it again or closes it (a git checkout or a sync client can
    /// remove a file mid-edit). For the rest, detect external edits: a clean note
    /// reloads, a dirty one raises the conflict banner.
    private func reconcileTabs() {
        guard let vault else { return }
        let fm = FileManager.default
        for buffer in openBuffers() {
            let gone = !fm.fileExists(atPath: buffer.file.url.path)
            let unsaved = buffer.isDirty || buffer.externalConflict != nil
            if gone && !unsaved && !buffer.missingOnDisk {
                closeTabs(of: buffer)
            } else if gone != buffer.missingOnDisk {
                buffer.missingOnDisk = gone
            }
        }
        for buffer in openBuffers() {
            guard let disk = try? vault.read(buffer.file) else { continue }
            let before = buffer.text
            saves.diskHolds(disk, for: buffer, byOthers: !OwnWrites.shared.wrote(disk, to: buffer.file.url))
            keepPlaces(in: buffer, from: before)
        }
        refreshLive()
        dedupeTabs()
        for pane in Array(panes) { closePaneIfEmpty(pane) }
    }

    /// The note's text was `before` until something outside changed it: every tab
    /// on it stays with the lines it was left at.
    private func keepPlaces(in buffer: NoteBuffer, from before: String) {
        guard !(before as NSString).isEqual(to: buffer.text) else { return }
        let shift = TextShift(from: before, to: buffer.text)
        for pane in panes {
            for idx in pane.tabs.indices where pane.tabs[idx].buffer === buffer {
                pane.tabs[idx].position.caret = shift.new(pane.tabs[idx].position.caret)
                pane.tabs[idx].position.top = pane.tabs[idx].position.top.map(shift.new)
            }
        }
    }

    /// Every open note's buffer, once each.
    private func openBuffers() -> [NoteBuffer] {
        var seen = Set<ObjectIdentifier>()
        return panes.flatMap(\.tabs).map(\.buffer).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private func closeTabs(of buffer: NoteBuffer) {
        for pane in panes {
            for tab in pane.tabs where tab.buffer === buffer { removeTab(tab.id, in: pane) }
        }
    }

    /// Keep one copy of each note. Two buffers for one file (renamed away with
    /// unsaved text, then back) merge into the one holding unsaved work — both
    /// stay if they hold different unsaved text, so nothing is dropped. Then each
    /// pane keeps one tab per note (the active one, carrying any pin).
    private func dedupeTabs() {
        let byFile = Dictionary(grouping: openBuffers(), by: { $0.file.url.standardizedFileURL })
        for (_, group) in byFile where group.count > 1 {
            let unsaved = group.filter { $0.isDirty || $0.externalConflict != nil || $0.missingOnDisk }
            if Set(unsaved.map(\.text)).count > 1 { continue }
            let live = liveBuffer
            let keep = unsaved.first ?? group.first { $0 === live } ?? group[0]
            for pane in panes {
                for idx in pane.tabs.indices where group.contains(where: { $0 === pane.tabs[idx].buffer }) {
                    pane.tabs[idx].buffer = keep
                }
            }
        }
        for pane in panes {
            var kept: [ObjectIdentifier: UUID] = [:]
            var dropped = Set<UUID>()
            for tab in pane.tabs {
                let key = ObjectIdentifier(tab.buffer)
                guard let other = kept[key] else { kept[key] = tab.id; continue }
                if tab.id == pane.activeTabID { dropped.insert(other); kept[key] = tab.id }
                else { dropped.insert(tab.id) }
            }
            guard !dropped.isEmpty else { continue }
            objectWillChange.send()
            for tab in pane.tabs where dropped.contains(tab.id) && tab.isPinned {
                if let keeper = pane.tabs.firstIndex(where: { $0.id == kept[ObjectIdentifier(tab.buffer)] }) {
                    pane.tabs[keeper].isPinned = true
                }
            }
            pane.tabs.removeAll { dropped.contains($0.id) }
        }
        persistPins()
        refreshLive()
    }

    /// Remove a tab (no save — file gone) from a specific pane.
    private func removeTab(_ id: UUID, in pane: Pane) {
        guard let idx = pane.tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActiveTab = pane.id == activePaneID && id == pane.activeTabID
        objectWillChange.send()
        let wasPinned = pane.tabs[idx].isPinned
        pane.tabs.remove(at: idx)
        if wasPinned { persistPins() }
        if wasActiveTab {
            if let next = pane.tabs[safe: idx] ?? pane.tabs.last {
                pane.activeTabID = next.id
                hydrate(from: next)
            } else {
                pane.activeTabID = nil
                if panes.count == 1 { clearActive() }
            }
        } else if id == pane.activeTabID {
            pane.activeTabID = pane.tabs[safe: idx]?.id ?? pane.tabs.last?.id
        }
    }

    /// Every note a `[[` link can point at: vault-relative paths without `.md`
    /// (what `openLink` resolves).
    public var linkTargets: [String] {
        guard vaultRoot != nil else { return [] }
        return files.map { file in
            let rel = relativePath(of: file.url)
            return rel.lowercased().hasSuffix(".md") ? String(rel.dropLast(3)) : rel
        }
    }

    /// Open the note a wiki/markdown link targets (filename base or vault-relative
    /// path, Obsidian-style, case-insensitive). No-op if nothing matches.
    public func openLink(_ target: String, newTab: Bool = false) {
        guard vaultRoot != nil else { return }
        let paths = files.map { relativePath(of: $0.url) }
        guard let path = LinkTarget.resolve(target, in: paths),
              let match = files.first(where: { relativePath(of: $0.url) == path }) else { return }
        open(match, newTab: newTab)
    }

    /// The note a link target names, for embeds and link previews: its title
    /// and text — an open tab's, unsaved edits included.
    public func notePreview(for target: String) -> NotePreview? {
        let paths = files.map { relativePath(of: $0.url) }
        guard let path = LinkTarget.resolve(target, in: paths),
              let file = files.first(where: { relativePath(of: $0.url) == path }) else { return nil }
        guard let text = buffer(for: file)?.text ?? (try? vault?.read(file)) else { return nil }
        return NotePreview(title: file.url.deletingPathExtension().lastPathComponent, text: text)
    }

    /// `url` relative to the vault root (its file name when outside it).
    public func relativePath(of url: URL) -> String {
        guard let vaultRoot else { return url.lastPathComponent }
        return Self.relativePath(of: url, in: vaultRoot)
    }

    private static func relativePath(of url: URL, in vaultRoot: URL) -> String {
        let root = vaultRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : url.lastPathComponent
    }

    /// Compare two file URLs that may have different symlink representations (macOS /var ↔ /private/var).
    /// Compares inodes when the file exists; falls back to path comparison otherwise.
    private func urlSameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        if stat(a.path, &sa) == 0, stat(b.path, &sb) == 0 {
            return sa.st_ino == sb.st_ino && sa.st_dev == sb.st_dev
        }
        // File doesn't exist yet or path is wrong — fall back to standardized comparison.
        return a.standardizedFileURL == b.standardizedFileURL
    }

    /// The open buffer for `file`, if any tab shows it.
    private func buffer(for file: MarkdownFile) -> NoteBuffer? {
        openBuffers().first { urlSameFile($0.file.url, file.url) }
    }

    /// Bring the working fields in line with the live buffer after a change made
    /// to buffers directly (reconcile, a background flush, a merge).
    private func refreshLive() {
        guard let b = liveBuffer else { return }
        if selectedFile?.url != b.file.url { selectedFile = b.file }
        // Code units, as in `isDirty`: text that only looks the same is a change.
        if !(activeText as NSString).isEqual(to: b.text) { activeText = b.text }
        if !(savedText as NSString).isEqual(to: b.savedText) { savedText = b.savedText }
        if externalConflict != b.externalConflict { externalConflict = b.externalConflict }
        if missingOnDisk != b.missingOnDisk { missingOnDisk = b.missingOnDisk }
    }

    /// Load the working fields from a tab's note (its buffer), and take the
    /// editor to where the tab left the note — unless the editor already shows
    /// it there (`keepingView`, a pane taking focus); it then reports its own
    /// caret and top line.
    private func hydrate(from tab: OpenTab, keepingView: Bool = false) {
        selectedFile = tab.file
        activeText = tab.text
        savedText = tab.savedText
        externalConflict = tab.externalConflict
        missingOnDisk = tab.missingOnDisk
        guard !keepingView else { return }
        let length = (tab.text as NSString).length
        let caret = min(max(tab.position.caret, 0), length)
        pendingCursorOffset = caret
        pendingJumpTopLine = tab.position.top.map { min(max($0, 0), length) }
        pendingJumpTopDelta = tab.position.topDelta ?? 0
        liveCaret = caret
        viewportTop = pendingJumpTopLine ?? 0
        sendFocus()
    }

    private func clearActive() {
        activePane?.activeTabID = nil
        selectedFile = nil
        activeText = ""
        savedText = ""
        externalConflict = nil
        missingOnDisk = false
    }

    /// Open a note, Obsidian-style: in the current tab, which remembers the note
    /// it showed for Back — or in a new tab when asked, or when the current tab
    /// is pinned. A note already open in this pane just brings its tab forward.
    public func open(_ file: MarkdownFile, newTab: Bool = false) {
        guard let pane = activePane else { return }
        if let existing = pane.tabs.first(where: { urlSameFile($0.file.url, file.url) }) {
            switchTab(existing.id); return
        }
        if !newTab, let idx = pane.tabs.firstIndex(where: { $0.id == pane.activeTabID }), !pane.tabs[idx].isPinned {
            let leaving = here(pane.tabs[idx])
            guard show(file, inTabAt: idx, of: pane) else { return }
            pane.tabs[idx].back.append(leaving)
            if pane.tabs[idx].back.count > Self.historyLimit { pane.tabs[idx].back.removeFirst() }
            pane.tabs[idx].forward.removeAll()
            return
        }
        // Already open in the other pane: show the same note (its buffer).
        if let shared = openBuffers().first(where: { urlSameFile($0.file.url, file.url) }) {
            flushPendingSave()
            var tab = OpenTab(file: file, text: "")
            tab.buffer = shared
            objectWillChange.send()
            pane.tabs.append(tab)
            pane.activeTabID = tab.id
            hydrate(from: tab)
            return
        }
        // Read before touching the current buffer. A note that can't be decoded
        // (not UTF-8) must not open as an empty buffer — the first keystroke would
        // autosave over the original bytes.
        guard let text = readForOpening(file) else { return }
        flushPendingSave()
        let tab = OpenTab(file: file, text: text)
        objectWillChange.send()
        pane.tabs.append(tab)
        pane.activeTabID = tab.id
        hydrate(from: tab)
    }

    /// A note's text for opening, or nil (and the user told) when it can't be
    /// read. A note that can't be decoded (not UTF-8) must not open as an empty
    /// buffer — the first keystroke would autosave over the original bytes.
    private func readForOpening(_ file: MarkdownFile) -> String? {
        if let text = try? vault?.read(file) { return text }
        notice = Notice(title: "Couldn\u{2019}t open note",
                        message: "Hanji couldn\u{2019}t read \u{201C}\(file.name)\u{201D} as UTF-8 text, so it left the note closed rather than risk overwriting it.")
        return nil
    }

    // MARK: Back / forward

    /// How many notes a tab remembers behind it.
    static let historyLimit = 100
    /// Where the live editor's caret is; the editor reports each move, so Back
    /// can return to it.
    private var liveCaret = 0
    public func caretMoved(to offset: Int) {
        liveCaret = offset
        updateLiveTab { $0.position.caret = offset }
        sendFocus()
    }

    /// The start of the editor's top visible line, as it scrolls, and how far
    /// into that line it's scrolled.
    public func viewportMoved(top offset: Int, delta: Double = 0) {
        viewportTop = offset
        updateLiveTab { $0.position.top = offset; $0.position.topDelta = delta }
        sendFocus()
    }
    private var viewportTop = 0

    /// The top visible line of the editor showing `tabID` — also an inactive
    /// pane's, which can be scrolled without taking focus. Only the live tab's
    /// moves the reader's focus.
    public func viewportMoved(top offset: Int, delta: Double = 0, inTab tabID: UUID) {
        if let pane = activePane, pane.activeTabID == tabID { return viewportMoved(top: offset, delta: delta) }
        for pane in panes {
            for idx in pane.tabs.indices where pane.tabs[idx].id == tabID {
                pane.tabs[idx].position.top = offset
                pane.tabs[idx].position.topDelta = delta
            }
        }
    }

    /// Change the live tab in place. Not a published change: it runs on every
    /// caret move.
    private func updateLiveTab(_ change: (inout OpenTab) -> Void) {
        guard let pane = activePane, let idx = pane.tabs.firstIndex(where: { $0.id == pane.activeTabID }) else { return }
        change(&pane.tabs[idx])
    }

    /// Where the reader is (see EditorContext.focusOffset). A subject, not
    /// @Published: it changes on every caret move, and objectWillChange would
    /// redraw the window each time.
    public var focusOffset: AnyPublisher<Int, Never> { focus.removeDuplicates().eraseToAnyPublisher() }
    private let focus = CurrentValueSubject<Int, Never>(0)
    private func sendFocus() { focus.send(isActiveTabReading ? viewportTop : liveCaret) }

    /// Jump the editor to `offset` with its line at the top.
    public func reveal(offset: Int) {
        pendingCursorOffset = offset
        pendingJumpToTop = true                  // after: setting the offset clears it
    }

    private var activeTabIndex: Int? {
        activePane.flatMap { pane in pane.tabs.firstIndex { $0.id == pane.activeTabID } }
    }
    /// A pinned tab keeps its note, so it doesn't step through history either.
    public var canGoBack: Bool {
        activeTabIndex.map { !activePane!.tabs[$0].isPinned && !activePane!.tabs[$0].back.isEmpty } ?? false
    }
    public var canGoForward: Bool {
        activeTabIndex.map { !activePane!.tabs[$0].isPinned && !activePane!.tabs[$0].forward.isEmpty } ?? false
    }
    public func goBack() { step(back: true) }
    public func goForward() { step(back: false) }

    /// The live tab's note and caret, as a history entry.
    private func here(_ tab: OpenTab) -> NavigationEntry {
        NavigationEntry(url: tab.file.url, caret: min(max(liveCaret, 0), (activeText as NSString).length))
    }

    /// One step back or forward in the active tab's history. Notes deleted since
    /// are skipped; a note that's open in another tab of this pane brings that
    /// tab forward instead (a pane shows each note once).
    private func step(back: Bool) {
        guard let pane = activePane, let idx = activeTabIndex, !pane.tabs[idx].isPinned else { return }
        while let entry = back ? pane.tabs[idx].back.popLast() : pane.tabs[idx].forward.popLast() {
            guard let file = files.first(where: { urlSameFile($0.url, entry.url) }) else { continue }
            func putBack() {
                if back { pane.tabs[idx].back.append(entry) } else { pane.tabs[idx].forward.append(entry) }
            }
            if let other = pane.tabs.first(where: { $0.id != pane.activeTabID && urlSameFile($0.file.url, file.url) }) {
                putBack()
                switchTab(other.id)
                return
            }
            let leaving = here(pane.tabs[idx])
            guard show(file, inTabAt: idx, of: pane, at: NotePosition(caret: entry.caret)) else { putBack(); return }
            if back { pane.tabs[idx].forward.append(leaving) } else { pane.tabs[idx].back.append(leaving) }
            return
        }
        objectWillChange.send()   // entries were dropped: the buttons may change
    }

    /// Show `file` in place of the note in the active pane's tab at `idx`. The
    /// note it leaves is saved first; if that can't happen (a conflict or a
    /// missing file waiting on the user, a failed write), the tab stays where it
    /// is — unless another tab still shows that note, which keeps it open.
    /// The note starts at `position`: its top, or a history entry's caret.
    private func show(_ file: MarkdownFile, inTabAt idx: Int, of pane: Pane,
                      at position: NotePosition = NotePosition()) -> Bool {
        let current = pane.tabs[idx]
        let buffer: NoteBuffer
        if let open = openBuffers().first(where: { urlSameFile($0.file.url, file.url) }) {
            buffer = open
        } else {
            guard let text = readForOpening(file) else { return false }
            buffer = NoteBuffer(file: file, text: text)
        }
        let stillShown = panes.contains { p in p.tabs.contains { $0.id != current.id && $0.buffer === current.buffer } }
        if stillShown {
            flushPendingSave()
        } else {
            saves.settle()
            if externalConflict != nil {
                notice = Notice(title: "Resolve the conflict first",
                                message: "\u{201C}\(current.file.name)\u{201D} changed on disk while it had unsaved edits. Choose \u{201C}Reload from disk\u{201D} or \u{201C}Keep my edits\u{201D} in the note before leaving it.")
                return false
            }
            if missingOnDisk {
                notice = Notice(title: "This note was removed on disk",
                                message: "\u{201C}\(current.file.name)\u{201D} was moved or deleted outside Hanji while it had unsaved edits. Choose \u{201C}Save again\u{201D} or \u{201C}Close without saving\u{201D} in the note before leaving it.")
                return false
            }
            guard flushPendingSave() else { return false }
        }
        objectWillChange.send()
        pane.tabs[idx].buffer = buffer
        pane.tabs[idx].position = position
        hydrate(from: pane.tabs[idx])
        return true
    }

    /// After a rename or move of `old` (a note, or a folder of them), point every
    /// tab's history at the new place.
    private func retargetHistory(from old: URL, to new: URL) {
        moveShortcuts(from: old, to: new)
        history?.move(from: relativePath(of: old), to: relativePath(of: new))
        let base = old.resolvingSymlinksInPath().path
        func moved(_ entry: NavigationEntry) -> NavigationEntry {
            let path = entry.url.resolvingSymlinksInPath().path
            var e = entry
            if path == base { e.url = new }
            else if path.hasPrefix(base + "/") { e.url = new.appendingPathComponent(String(path.dropFirst(base.count + 1))) }
            return e
        }
        for pane in panes {
            for i in pane.tabs.indices {
                pane.tabs[i].back = pane.tabs[i].back.map(moved)
                pane.tabs[i].forward = pane.tabs[i].forward.map(moved)
            }
        }
    }

    /// Make an already-open tab active.
    public func switchTab(_ id: UUID) {
        guard let pane = activePane, id != pane.activeTabID,
              let tab = pane.tabs.first(where: { $0.id == id }) else { return }
        flushPendingSave()
        objectWillChange.send()
        pane.activeTabID = id
        hydrate(from: tab)
    }

    /// ⌘T: an empty "New tab" in the active pane, as in Obsidian — no note is
    /// created. The open tabs stay; none is active, so the pane shows the empty
    /// page, and the next note opened (⌘P, ⌘O, a link, the file tree) lands in
    /// a tab of its own.
    public func newEmptyTab() {
        guard vault != nil, let pane = activePane, pane.activeTabID != nil else { return }
        flushPendingSave()
        resignEditorFocus()   // the editor view is about to be torn down
        objectWillChange.send()
        clearActive()
    }

    /// The active pane is showing the empty "New tab" page while it has tabs.
    public var isShowingEmptyTab: Bool {
        guard let pane = activePane else { return false }
        return pane.activeTabID == nil && !pane.tabs.isEmpty
    }

    /// Close the empty "New tab": back to the pane's last tab.
    public func closeEmptyTab() {
        guard isShowingEmptyTab, let last = activePane?.tabs.last else { return }
        switchTab(last.id)
    }

    /// Close a tab (saving it if dirty); a neighbor becomes active, or the
    /// editor clears if it was the last tab.
    public func closeTab(_ id: UUID) {
        guard let pane = activePane, let idx = pane.tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = id == pane.activeTabID
        // Pinned tabs stay until unpinned (⌘W and the tab's close button do nothing).
        if pane.tabs[idx].isPinned { return }
        saves.settle()
        // A tab still waiting on the "changed on disk" banner holds two versions the
        // user hasn't chosen between: closing would either drop the edits or write
        // them over the other version. Ask for the choice first.
        if (wasActive ? externalConflict : pane.tabs[idx].externalConflict) != nil {
            notice = Notice(title: "Resolve the conflict first",
                            message: "\u{201C}\(pane.tabs[idx].file.name)\u{201D} changed on disk while it had unsaved edits. Choose \u{201C}Reload from disk\u{201D} or \u{201C}Keep my edits\u{201D} in the note before closing it.")
            return
        }
        if wasActive ? missingOnDisk : pane.tabs[idx].missingOnDisk {
            notice = Notice(title: "This note was removed on disk",
                            message: "\u{201C}\(pane.tabs[idx].file.name)\u{201D} was moved or deleted outside Hanji while it had unsaved edits. Choose \u{201C}Save again\u{201D} or \u{201C}Close without saving\u{201D} in the note.")
            return
        }
        // A tab whose edits couldn't be saved stays open — closing it would throw them away.
        guard let vault, saves.save(pane.tabs[idx].buffer, in: vault) else { return }
        objectWillChange.send()
        pane.tabs.remove(at: idx)
        if wasActive {
            if let next = pane.tabs[safe: idx] ?? pane.tabs.last {
                pane.activeTabID = next.id
                hydrate(from: next)
            } else {
                pane.activeTabID = nil
                closePaneIfEmpty(pane)
            }
        }
    }

    /// Remove an emptied pane and re-activate another; for the lone pane, clear.
    /// Resign the editor's first responder *now* (on the main thread, outside any
    /// SwiftUI view-graph update) before a structural change tears its NSTextView
    /// out of the window. If the text view is still first responder when SwiftUI
    /// removes it, AppKit deactivates its input context synchronously, pumping a
    /// nested runloop (IMK XPC) that re-enters SwiftUI's update → unbounded
    /// recursion that pins a core at 100% and hangs the app.
    private func resignEditorFocus() {
        NSApp?.keyWindow?.makeFirstResponder(nil)
    }

    private func closePaneIfEmpty(_ pane: Pane) {
        guard pane.tabs.isEmpty else { return }
        if panes.count > 1 {
            resignEditorFocus()   // the collapsing pane's editor view is about to be torn down
            let wasActive = pane.id == activePaneID
            panes.removeAll { $0.id == pane.id }
            // The other pane closing leaves the live buffer — what's being typed — alone.
            guard wasActive else { return }
            let first = panes[0]
            activePaneID = first.id
            if let t = first.tabs.first(where: { $0.id == first.activeTabID }) { hydrate(from: t) }
            else { clearActive() }
        } else {
            clearActive()
        }
    }

    /// Focus another pane: persist the live working state into the current pane's
    /// active tab, then hydrate from the target pane's active tab. Its editor
    /// keeps showing that note where it was — scrolled, with the caret a click
    /// just put there — so there's no jump to its top.
    public func focusPane(_ id: UUID) {
        guard id != activePaneID, let target = panes.first(where: { $0.id == id }) else { return }
        flushPendingSave()
        activePaneID = id
        if let tab = target.tabs.first(where: { $0.id == target.activeTabID }) { hydrate(from: tab, keepingView: true) }
        else { clearActive() }
    }

    /// Open the active document in a new right pane (no-op if already split or empty).
    public func splitRight() {
        guard panes.count == 1, let cur = activePane, let id = cur.activeTabID else { return }
        resignEditorFocus()   // the single-pane editor is rebuilt into a fresh HSplitView; resign FR first
        flushPendingSave()
        guard let original = cur.tabs.first(where: { $0.id == id }) else { return }
        let snapshot = OpenTab(sharing: original)   // same note, its own identity (pin, close, move)
        let right = Pane(tabs: [snapshot], activeTabID: snapshot.id)
        panes.append(right)
        activePaneID = right.id
        hydrate(from: snapshot)
    }

    /// Accept only files already in this vault. Reuse an existing tab or
    /// buffer and never replace the active document with the dropped one.
    @discardableResult
    public func dropNotes(_ urls: [URL], before target: UUID?, in pane: Pane) -> Bool {
        guard let vault, panes.contains(where: { $0 === pane }) else { return false }
        let notes = urls.compactMap { url in
            url.isFileURL ? files.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) : nil
        }
        guard !notes.isEmpty else { return false }
        let session = vaultSession
        dropQueue.async { [weak self] in
            let loaded = notes.map { ($0, try? vault.read($0)) }
            DispatchQueue.main.async {
                guard let self, self.vaultSession == session, self.panes.contains(where: { $0 === pane }) else { return }
                for (file, text) in loaded where self.files.contains(file) {
                    let existing = self.openBuffers().first { $0.file == file }
                    guard text != nil || existing != nil else {
                        self.notice = Notice(title: "Couldn’t open note", message: file.name)
                        continue
                    }
                    if let old = self.liveBuffer { self.saves.autosave(old, in: vault) }
                    self.activePaneID = pane.id
                    if let current = pane.tabs.first(where: { $0.file == file }) {
                        pane.activeTabID = current.id
                        self.hydrate(from: current)
                    } else {
                        var tab = OpenTab(file: file, text: text ?? "")
                        if let existing { tab.buffer = existing }
                        pane.tabs.append(tab)
                        pane.activeTabID = tab.id
                        self.hydrate(from: tab)
                        self.moveTab(tab.id, before: target, in: pane)
                    }
                }
            }
        }
        return true
    }

    /// Move `sourceID` to just before `targetID` within `pane` (insert-style);
    /// `targetID == nil` moves it to the end. Pure positional change — the active
    /// tab and the live working fields are untouched. No-op if source == target
    /// or either id is absent.
    public func moveTab(_ sourceID: UUID, before targetID: UUID?, in pane: Pane) {
        guard sourceID != targetID,
              let from = pane.tabs.firstIndex(where: { $0.id == sourceID }) else { return }
        objectWillChange.send()
        let moved = pane.tabs.remove(at: from)
        if let targetID, let to = pane.tabs.firstIndex(where: { $0.id == targetID }) {
            pane.tabs.insert(moved, at: to)
        } else {
            pane.tabs.append(moved)
        }
    }

    /// Which side a tab is sent to. Left = `panes[0]`, right = `panes[1]`.
    public enum PaneSide { case left, right }

    /// Whether `moveTabToSide(tabID, side)` would change anything: a neighbour
    /// pane on that side exists (merge), or there's room for a new pane
    /// (`panes.count < 2`) and the source keeps at least one tab.
    public func canMoveTab(_ tabID: UUID, _ side: PaneSide) -> Bool {
        guard let srcIndex = panes.firstIndex(where: { p in p.tabs.contains(where: { $0.id == tabID }) })
        else { return false }
        let neighbour = side == .right ? srcIndex + 1 : srcIndex - 1
        if neighbour >= 0 && neighbour < panes.count { return true }
        return panes.count < 2 && panes[srcIndex].tabs.count >= 2
    }

    /// Move the tab into the pane on `side`: merge into an existing neighbour, or
    /// create a new pane there (only when there's room and the source keeps a
    /// tab). The moved tab becomes that pane's active tab and the pane is focused;
    /// an emptied source pane collapses. No-op when the move is impossible.
    public func moveTabToSide(_ tabID: UUID, _ side: PaneSide) {
        guard let srcIndex = panes.firstIndex(where: { p in p.tabs.contains(where: { $0.id == tabID }) }),
              let tabIdx = panes[srcIndex].tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let src = panes[srcIndex]
        let neighbourIndex = side == .right ? srcIndex + 1 : srcIndex - 1
        let hasNeighbour = neighbourIndex >= 0 && neighbourIndex < panes.count
        guard hasNeighbour || (panes.count < 2 && src.tabs.count >= 2) else { return }
        resignEditorFocus()   // panes change rebuilds editor views (incl. 1→2 fresh HSplitView); resign FR first

        // The move ends in `hydrate(from:)`; the working fields already live in
        // their buffer, so nothing is lost. Save first, same order as focusPane.
        flushPendingSave()

        objectWillChange.send()
        let snapshot = src.tabs[tabIdx]
        let movedActive = tabID == src.activeTabID
        src.tabs.remove(at: tabIdx)
        if movedActive { src.activeTabID = src.tabs[safe: tabIdx]?.id ?? src.tabs.last?.id }

        let target: Pane
        if hasNeighbour {
            target = panes[neighbourIndex]
            if let existing = target.tabs.firstIndex(where: { $0.buffer === snapshot.buffer }) {
                // That pane already shows this note — the same buffer, so nothing
                // is lost by going to its tab (which takes over any pin).
                if snapshot.isPinned { target.tabs[existing].isPinned = true }
                target.tabs[existing].isReading = snapshot.isReading
                target.activeTabID = target.tabs[existing].id
                activePaneID = target.id
                hydrate(from: target.tabs[existing])
                persistPins()
                closePaneIfEmpty(src)
                return
            }
            if target.tabs.contains(where: { urlSameFile($0.file.url, snapshot.file.url) }) {
                // Same file, a different buffer (renamed away and back): dedupeTabs
                // keeps the copy holding unsaved work.
                target.tabs.append(snapshot)
                target.activeTabID = snapshot.id
                activePaneID = target.id
                hydrate(from: snapshot)
                dedupeTabs()
                closePaneIfEmpty(src)
                return
            }
            target.tabs.append(snapshot)
        } else {
            let newPane = Pane(tabs: [snapshot], activeTabID: snapshot.id)
            panes.insert(newPane, at: side == .right ? srcIndex + 1 : srcIndex)
            target = newPane
        }
        target.activeTabID = snapshot.id
        activePaneID = target.id
        hydrate(from: snapshot)
        closePaneIfEmpty(src)
    }

    /// Save everything before the app quits or the vault closes: the open note
    /// (even mid-debounce), every other open note, and whatever autosave is still
    /// in flight. Returns the notes whose edits are still only in memory — a
    /// failed write or an unresolved conflict — so the caller can stop and say so.
    public func saveAllForClose() -> [String] {
        persistWorkspace()                       // the tabs to reopen with the vault
        guard let vault else { return [] }
        let live = liveBuffer                    // first: its failure is the one reported
        let notes = (live.map { [$0] } ?? []) + openBuffers().filter { $0 !== live }
        let missed = saves.saveAll(notes, in: vault), unsaved = missed.map(\.file.name)
        // The next reindex may be at the next launch, too late to tell these are ours.
        for note in notes where !missed.contains(where: { $0 === note }) { keepVersion(of: relativePath(of: note.file.url), note.text) }
        var seen = Set<String>()
        return unsaved.filter { seen.insert($0).inserted }
    }

    /// "“A.md”" / "“A.md” and “B.md”" / "“A.md”, “B.md” and 3 more".
    static func list(_ names: [String]) -> String {
        let quoted = names.map { "\u{201C}\($0)\u{201D}" }
        switch quoted.count {
        case 0: return ""
        case 1: return quoted[0]
        case 2, 3: return quoted.dropLast().joined(separator: ", ") + " and " + quoted.last!
        default: return quoted.prefix(2).joined(separator: ", ") + " and \(quoted.count - 2) more"
        }
    }

    /// Toolbar/menu "Save" — writes only if there are unsaved changes.
    public func save() { flushPendingSave() }

    /// Synchronous write — used for note switch, quit, and tests where the bytes
    /// must hit disk before the next step. Idempotent when clean. Returns false
    /// when the open note's edits are still only in memory: the write failed (the
    /// user has been told) or a conflict is waiting to be resolved.
    @discardableResult
    public func flushPendingSave() -> Bool {
        guard !relocating else { return false }
        guard let vault, let note = liveBuffer else { return true }
        return saves.save(note, in: vault)
    }

    /// Before moving or rewriting files: let any in-flight autosave land (so it
    /// can't recreate a path that's about to move) and save the open note.
    private func settleSaves() {
        saves.settle()
        flushPendingSave()
    }

    /// Open tabs showing `url` itself or — for a folder — a note inside it, with
    /// each one's path below `url` ("" for the item itself). Captured before a
    /// rename/move/undo so the tabs can follow the file to its new place.
    private func tabsFollowing(_ url: URL) -> [(pane: Pane, tabID: UUID, suffix: String)] {
        let base = url.resolvingSymlinksInPath().path
        var out: [(pane: Pane, tabID: UUID, suffix: String)] = []
        for pane in panes {
            for tab in pane.tabs {
                let path = tab.file.url.resolvingSymlinksInPath().path
                if path == base || urlSameFile(tab.file.url, url) {
                    out.append((pane, tab.id, ""))
                } else if path.hasPrefix(base + "/") {
                    out.append((pane, tab.id, String(path.dropFirst(base.count + 1))))
                }
            }
        }
        return out
    }

    private func retarget(_ followers: [(pane: Pane, tabID: UUID, suffix: String)], to newURL: URL) {
        for f in followers {
            guard let idx = f.pane.tabs.firstIndex(where: { $0.id == f.tabID }) else { continue }
            let file = MarkdownFile(url: f.suffix.isEmpty ? newURL : newURL.appendingPathComponent(f.suffix))
            f.pane.tabs[idx].file = file
            if f.pane.id == activePaneID && f.tabID == f.pane.activeTabID { selectedFile = file }
        }
        persistPins()
        dedupeTabs()
    }

    private func reportSaveFailure(_ file: MarkdownFile, _ error: Error) {
        guard notice == nil else { return }   // one alert at a time, not one per keystroke
        notice = Notice(title: "Couldn\u{2019}t save note",
                        message: "Hanji couldn\u{2019}t save \u{201C}\(file.name)\u{201D}: \(error.localizedDescription) Your edits are still open and will be saved once the note can be written.")
    }

    /// Background reindex. A full pass with mtime-skip is cheap and
    /// self-correcting, so every write path and the FS watcher just call this;
    /// a burst of calls costs the running pass and one more.
    public func scheduleReindex() {
        guard let index = searchIndex, let root = vaultRoot else { return }
        let recorder = recorder
        reindexing.request { [weak self] in
            guard (try? index.reindexAll(vault: root)) != nil else { return }
            recorder?.passDone()
            DispatchQueue.main.async {
                guard let self, self.searchIndex === index else { return }   // another vault is open
                self.searchIndexUpdatedAt = Date()
            }
        }
    }

    // MARK: - Changes by other apps

    /// Where the open note differs from what it was before another app changed
    /// it, in order; empty when none did, or that was undone or dismissed.
    public var placesChangedByOthers: [Range<Int>] {
        guard let note = liveBuffer, let before = note.beforeOthers else { return [] }
        return LineDiff(from: before, to: note.text).changedRanges
    }

    /// Go to the next of those places below the caret, or back to the first.
    public func showNextChangeByOthers() {
        let places = placesChangedByOthers
        pendingCursorOffset = (places.first { $0.lowerBound > liveCaret } ?? places.first)?.lowerBound
    }

    /// The user has seen what the other app changed.
    public func dismissChangesByOthers() {
        guard let note = liveBuffer else { return }
        objectWillChange.send()
        note.beforeOthers = nil
    }

    // MARK: - hanji:// addresses

    /// Read an address and go where it points; nil, with a notice, when it can't.
    public func follow(address url: URL) -> HanjiLink? {
        guard let link = HanjiLink(url) else {
            notice = Notice(title: "Couldn\u{2019}t open the link",
                            message: "Hanji doesn\u{2019}t know what \u{201C}\(url.absoluteString.prefix(200))\u{201D} means.")
            return nil
        }
        return follow(link) ? link : nil
    }

    /// Go where an address points: its vault, and its note. Searching and other
    /// apps' changes are for the window to show. An address can come from
    /// anywhere — a web page too — so it only opens vaults the user has opened
    /// before and notes that are there. False, with a notice, when it can't.
    public func follow(_ link: HanjiLink) -> Bool {
        func refuse(_ why: String) -> Bool {
            notice = Notice(title: "Couldn\u{2019}t open the link", message: why)
            return false
        }
        if let wanted = link.vault {
            let known = (vaultRoot.map { [$0] } ?? []) + recentVaults
            guard let root = known.first(where: { $0.standardizedFileURL.path == URL(fileURLWithPath: wanted).standardizedFileURL.path })
                ?? known.first(where: { $0.lastPathComponent.lowercased() == wanted.lowercased() }),
                fm.fileExists(atPath: root.path) else {
                return refuse("Hanji hasn\u{2019}t opened a vault called \u{201C}\(wanted)\u{201D} before. Open it once, then try the link again.")
            }
            if root.standardizedFileURL != vaultRoot?.standardizedFileURL {
                openVault(at: root)
                guard vaultRoot == root else { return false }        // unsaved edits; it said so
            }
        }
        guard let vault, vaultRoot != nil else { return refuse("Open a vault first.") }
        guard case .open(let note, let place) = link.action else { return true }
        var paths = files.map { relativePath(of: $0.url) }
        if LinkTarget.resolve(note, in: paths) == nil {              // made a moment ago
            files = (try? vault.markdownFiles()) ?? files
            paths = files.map { relativePath(of: $0.url) }
        }
        guard let path = paths.first(where: { $0 == note }) ?? LinkTarget.resolve(note, in: paths) else {
            return refuse("There\u{2019}s no note \u{201C}\(note)\u{201D} in this vault.")
        }
        openNote(relativePath: path)
        guard let text = liveBuffer?.text else { return true }
        switch place {
        case .heading(let title):
            let key = title.trimmingCharacters(in: .whitespaces).lowercased()
            if let heading = Outline.headings(in: text).first(where: { $0.title.lowercased() == key }) { pendingCursorOffset = heading.offset }
        case .line(let line):
            let lines = LineDiff.Lines(text)
            pendingCursorOffset = lines.starts[min(line, lines.count) - 1]
        case nil: break
        }
        return true
    }

    // MARK: - Earlier versions

    /// Keep what's in the file at `path` now, ahead of the reindex that would.
    private func keepVersion(of path: String, _ text: String) {
        guard let history, let root = vaultRoot, let before = try? searchIndex?.body(of: path), before != text else { return }
        let ours = OwnWrites.shared.wrote(text, to: root.appendingPathComponent(path))
        history.record(path, before: before, after: text, by: ours ? .hanji : .others)
    }

    /// Put an earlier version of a note back — over the note as it is now, which
    /// becomes a version too, or where it was when it's been deleted. In an open
    /// note ⌘Z takes it back. False when nothing was changed; the user is told why.
    @discardableResult
    public func restore(_ version: NoteVersion) -> Bool {
        guard let vault, let root = vaultRoot, let history, let text = try? history.text(of: version) else { return false }
        func refuse(_ why: String) -> Bool {
            notice = Notice(title: "Not restored", message: why)
            return false
        }
        settleSaves()
        let url = root.appendingPathComponent(version.path), file = MarkdownFile(url: url)
        if let open = openBuffers().first(where: { urlSameFile($0.file.url, url) }),
           open.externalConflict != nil || open.missingOnDisk || !saves.save(open, in: vault) {
            return refuse("\u{201C}\(file.name)\u{201D} has edits that aren\u{2019}t saved yet. Resolve or save them first.")
        }
        let now = try? vault.read(file)
        if let now { keepVersion(of: version.path, now) }
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try vault.write(text, to: file)
        } catch {
            return refuse("Hanji couldn\u{2019}t write \u{201C}\(file.name)\u{201D}: \(error.localizedDescription)")
        }
        history.record(version.path, before: now, after: text, by: .restored)
        reloadTree()
        announce("Restored \(url.deletingPathExtension().lastPathComponent)")
        return true
    }

    // MARK: - Pinned tabs

    /// Pin or unpin a tab (in any pane).
    public func togglePin(_ tabID: UUID) {
        guard let pane = panes.first(where: { $0.tabs.contains { $0.id == tabID } }),
              let idx = pane.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        objectWillChange.send()
        pane.tabs[idx].isPinned.toggle()
        persistPins()
    }

    // MARK: - Reading mode

    /// Reading mode on or off for a tab (in any pane); remembered for pinned tabs.
    public func toggleReading(_ tabID: UUID) {
        guard let pane = panes.first(where: { $0.tabs.contains { $0.id == tabID } }),
              let idx = pane.tabs.firstIndex(where: { $0.id == tabID }) else { return }
        objectWillChange.send()
        pane.tabs[idx].isReading.toggle()
        persistPins()
        sendFocus()
    }

    /// Whether the active tab is in reading mode (View ▸ Reading Mode's check).
    public var isActiveTabReading: Bool {
        activeTabIndex.map { activePane!.tabs[$0].isReading } ?? false
    }

    /// The vault's pinned notes, vault-relative, in tab order (left pane first),
    /// and which of them are in reading mode.
    private func persistPins() {
        guard let root = vaultRoot else { return }
        defaults.set(pinnedPaths(root) { _ in true }, forKey: Self.pinsKey(root))
        defaults.set(pinnedPaths(root) { $0.isReading }, forKey: Self.readingKey(root))
    }

    private func pinnedPaths(_ root: URL, where include: (OpenTab) -> Bool) -> [String] {
        let prefix = root.standardizedFileURL.path + "/"
        var seen = Set<String>()
        return panes.flatMap(\.tabs).filter { $0.isPinned && include($0) }.compactMap { tab -> String? in
            let path = tab.file.url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { return nil }
            let rel = String(path.dropFirst(prefix.count))
            return seen.insert(rel).inserted ? rel : nil
        }
    }

    /// Reopen the vault's pinned notes as pinned tabs; the first one is shown.
    /// A pinned note that no longer exists is dropped from the list.
    private func restorePins() {
        guard let root = vaultRoot, let pane = activePane,
              let paths = defaults.stringArray(forKey: Self.pinsKey(root)), !paths.isEmpty else { return }
        let reading = Set(defaults.stringArray(forKey: Self.readingKey(root)) ?? [])
        for rel in paths {
            guard let url = urlInsideVault(rel), FileManager.default.fileExists(atPath: url.path) else { continue }
            openNote(relativePath: rel, newTab: true)
            if let idx = pane.tabs.firstIndex(where: { $0.file.url.standardizedFileURL == url.standardizedFileURL }) {
                pane.tabs[idx].isPinned = true
                pane.tabs[idx].isReading = reading.contains(rel)
            }
        }
        if let first = pane.tabs.first, first.id != pane.activeTabID { switchTab(first.id) }
        persistPins()
    }

    // MARK: - Workspace

    /// The open tabs of a vault, as stored for the next time it's opened.
    private struct Workspace: Codable {
        struct Tab: Codable {
            var path: String                     // vault-relative
            var pinned: Bool
            var reading: Bool
            var position: NotePosition
        }
        struct PaneLayout: Codable {
            var tabs: [Tab]
            var shown: Int?                      // index of the tab the pane shows
        }
        var panes: [PaneLayout]
        var activePane: Int
    }

    /// Remember the vault's tabs: every pane's, in order, with pins, reading
    /// mode, which one each pane shows, the active pane, and where each note
    /// was left. Notes outside the vault aren't kept.
    private func persistWorkspace() {
        guard let root = vaultRoot else { return }
        let prefix = root.standardizedFileURL.path + "/"
        let layouts = panes.map { pane -> Workspace.PaneLayout in
            var tabs: [Workspace.Tab] = []
            var shown: Int?
            for tab in pane.tabs {
                let path = tab.file.url.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { continue }
                if tab.id == pane.activeTabID { shown = tabs.count }
                tabs.append(Workspace.Tab(path: String(path.dropFirst(prefix.count)), pinned: tab.isPinned,
                                          reading: tab.isReading, position: tab.position))
            }
            return Workspace.PaneLayout(tabs: tabs, shown: shown)
        }
        let workspace = Workspace(panes: layouts, activePane: panes.firstIndex { $0.id == activePaneID } ?? 0)
        // The debounced save follows every pause in typing; most find nothing new.
        guard let data = try? JSONEncoder().encode(workspace), data != storedWorkspace[root] else { return }
        defaults.set(data, forKey: Self.workspaceKey(root))
        storedWorkspace[root] = data
    }
    /// What `persistWorkspace` last wrote, per vault.
    private var storedWorkspace: [URL: Data] = [:]

    /// Reopen the vault's stored tabs, each note where it was left. Notes gone
    /// since (or no longer readable) drop out, a pane left without tabs goes,
    /// and a pane whose shown tab went shows its neighbour, as on close. False
    /// when nothing is stored (a vault last opened by an older build).
    private func restoreWorkspace() -> Bool {
        guard let root = vaultRoot, let vault, let data = defaults.data(forKey: Self.workspaceKey(root)),
              let workspace = try? JSONDecoder().decode(Workspace.self, from: data) else { return false }
        var opened: [String: OpenTab] = [:]      // a note in both panes is one buffer
        var restored: [(pane: Pane, wasActive: Bool)] = []
        for (paneIndex, layout) in workspace.panes.enumerated() {
            var tabs: [OpenTab] = []
            var shown: UUID?
            for (i, saved) in layout.tabs.enumerated() {
                guard let url = urlInsideVault(saved.path),
                      let file = files.first(where: { $0.url.standardizedFileURL == url }),
                      !tabs.contains(where: { $0.file.url.standardizedFileURL == url }) else { continue }
                var tab: OpenTab
                if let other = opened[saved.path] {
                    tab = OpenTab(sharing: other)
                } else {
                    guard let text = try? vault.read(file) else { continue }
                    tab = OpenTab(file: file, text: text)
                    opened[saved.path] = tab
                }
                tab.isPinned = saved.pinned
                tab.isReading = saved.reading
                tab.position = saved.position
                if i == layout.shown || (shown == nil && layout.shown.map { i > $0 } == true) { shown = tab.id }
                tabs.append(tab)
            }
            guard !tabs.isEmpty else { continue }
            restored.append((Pane(tabs: tabs, activeTabID: shown ?? tabs.last?.id), paneIndex == workspace.activePane))
        }
        guard !restored.isEmpty else { return true }
        panes = restored.map(\.pane)
        let active = restored.first(where: \.wasActive)?.pane ?? panes[0]
        activePaneID = active.id
        if let tab = active.tabs.first(where: { $0.id == active.activeTabID }) { hydrate(from: tab) }
        return true
    }

    // MARK: - Recent vaults

    private func addRecent(_ root: URL) {
        let std = root.standardizedFileURL
        var list = recentVaults.filter { $0.standardizedFileURL != std }
        list.insert(std, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        recentVaults = list
        persistRecents()
    }

    public func removeRecent(_ url: URL) {
        recentVaults.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        persistRecents()
    }

    public func clearRecents() {
        recentVaults = []
        persistRecents()
    }

    private func persistRecents() {
        defaults.set(recentVaults.map { $0.path }, forKey: Self.recentsKey)
    }

    // MARK: - File management (file tree)

    /// An undoable sidebar file operation (see `undoLastFileOperation`).
    /// A file's text before and after Hanji rewrote it (a replace, a rename's links).
    public typealias RewrittenNote = (url: URL, previous: String, replaced: String)

    public enum FileOperation {
        case created(URL)
        /// `links`: the notes whose links to it were rewritten, undone with it.
        case renamed(from: URL, to: URL, links: [RewrittenNote])
        case moved(from: URL, to: URL, links: [RewrittenNote])
        case trashed(original: URL, trashed: URL)
        case copied(URL)          // duplicate / import results
        /// A vault-wide replace, with each rewritten file's text before and after.
        /// One entry covers the whole batch so undo can't leave the vault
        /// half-replaced; the "after" text lets undo skip files changed since.
        case replaced([RewrittenNote])
    }

    @Published public private(set) var fileOperations: [FileOperation] = []
    /// How many operations ⌥⌘Z can walk back. Replace batches hold whole file
    /// texts, so the history can't be allowed to grow without bound.
    private static let undoLimit = 100

    private func record(_ op: FileOperation) {
        fileOperations.append(op)
        if fileOperations.count > Self.undoLimit { fileOperations.removeFirst(fileOperations.count - Self.undoLimit) }
    }
    public var canUndoFileOperation: Bool { !fileOperations.isEmpty }

    /// Undo the most recent file operation (create/rename/move/trash/duplicate/import).
    /// One that can't be undone right now changes nothing, says why, and stays
    /// on the stack to try again — unless what it would bring back is gone.
    public func undoLastFileOperation() {
        guard !relocating else { return }
        guard let v = vault else { return }
        settleSaves()
        guard let op = fileOperations.popLast() else { return }
        switch op {
        case .created(let url), .copied(let url):
            // A created folder that has gained notes since (a sync client, a move)
            // isn't this operation's to throw away.
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDir, let contents = try? fm.contentsOfDirectory(atPath: url.path),
               contents.contains(where: { !$0.hasPrefix(".") }) {
                notice = Notice(title: "Not undone",
                                message: "\u{201C}\(url.lastPathComponent)\u{201D} has notes in it now, so Hanji left it in place.")
                break
            }
            do { try v.delete(url) } catch {                // to Trash, still recoverable
                guard !isGone(url) else { break }
                undoFailed(op, "Hanji couldn\u{2019}t move \u{201C}\(url.lastPathComponent)\u{201D} to the Trash: \(error.localizedDescription)")
            }
        case .renamed(let from, let to, let links), .moved(let from, let to, let links):
            guard !isGone(to) else { reportGone(to); break }
            let followers = tabsFollowing(to)
            // The rewritten notes' URLs are the ones after the move: find where
            // undoing it puts them while the files are still there to compare.
            let restored = links.map { (url: place(of: $0.url, moving: to, to: from), previous: $0.previous, replaced: $0.replaced) }
            // The move first: if it can't happen, the links still name the note.
            OwnWrites.shared.willRemove(to)
            OwnWrites.shared.willPlace(from)
            do { try fm.moveItem(at: to, to: from) } catch {
                let why = (error as? CocoaError)?.code == .fileWriteFileExists
                    ? "There\u{2019}s another \u{201C}\(from.lastPathComponent)\u{201D} in its old place. Move or rename that one in Finder first: done in Hanji, it would be the next thing undone."
                    : error.localizedDescription
                undoFailed(op, "Hanji left \u{201C}\(to.lastPathComponent)\u{201D} and the links to it as they are. \(why)")
                break
            }
            moveShortcuts(from: to, to: from)
            history?.move(from: relativePath(of: to), to: relativePath(of: from))
            retarget(followers, to: from)
            restore(restored, after: "the rename")
        case .trashed(let original, let trashed):
            guard !isGone(trashed) else { reportGone(original); break }
            // Something new took its place meanwhile (a note created over it):
            // that goes to the Trash, so the undo still never destroys anything.
            do { try v.restoreFromTrash(trashed, to: original) } catch {
                var message = "Hanji couldn\u{2019}t bring \u{201C}\(original.lastPathComponent)\u{201D} back from the Trash: \(error.localizedDescription)"
                if case VaultError.leftInTrash(let newer, _) = error {
                    message += " The newer note that was in its place is in the Trash too, at \(newer.path)."
                }
                undoFailed(op, message)
            }
        case .replaced(let entries):
            restore(entries, after: "the replace")
        }
        reloadTree()
    }

    /// Keep an operation that couldn't be undone for another try, and say why.
    private func undoFailed(_ op: FileOperation, _ message: String) {
        record(op)
        notice = Notice(title: "Not undone", message: message + " Undo File Operation (\u{2325}\u{2318}Z) tries again.")
    }

    private func reportGone(_ url: URL) {
        notice = Notice(title: "Not undone",
                        message: "\u{201C}\(url.lastPathComponent)\u{201D} has been moved or deleted outside Hanji since, so there\u{2019}s nothing to put back.")
    }

    /// Nothing at `url` — not merely something that can't be looked at, or a
    /// link whose target is missing.
    private func isGone(_ url: URL) -> Bool {
        do { _ = try fm.attributesOfItem(atPath: url.path); return false }
        catch { return (error as? CocoaError)?.code == .fileReadNoSuchFile }
    }

    /// Where `url` ends up when `old` (it, or a folder it's in) moves to `new`.
    private func place(of url: URL, moving old: URL, to new: URL) -> URL {
        let path = relativePath(of: url), base = relativePath(of: old)
        if path == base { return new }
        return path.hasPrefix(base + "/") ? new.appendingPathComponent(String(path.dropFirst(base.count + 1))) : url
    }

    /// Put back the texts Hanji rewrote — only in files that still hold exactly
    /// what it wrote. One edited since keeps the newer text, and one moved or
    /// deleted since stays gone: an undo must not destroy newer work or
    /// resurrect a note. Same atomic write path the rewrite used. Files left
    /// alone are named; those that couldn't be read or written are the next undo.
    private func restore(_ notes: [RewrittenNote], after what: String) {
        guard let v = vault else { return }
        var changed: [String] = [], failed: [RewrittenNote] = []
        for entry in notes {
            let file = MarkdownFile(url: entry.url)
            do {
                guard try v.read(file) == entry.replaced else { changed.append(file.name); continue }
                try v.write(entry.previous, to: file)
            } catch let error as CocoaError where Self.notOurText.contains(error.code) {
                changed.append(file.name)
            } catch {
                failed.append(entry)                 // can't be reached now; it may still hold our text
            }
        }
        var message: [String] = []
        if !changed.isEmpty {
            message.append("\(Self.list(changed)) changed after \(what), so Hanji left \(changed.count == 1 ? "it" : "them") as \(changed.count == 1 ? "it is" : "they are").")
        }
        if !failed.isEmpty {
            record(.replaced(failed))
            message.append("Hanji couldn\u{2019}t restore \(Self.list(failed.map(\.url.lastPathComponent))). Undo File Operation (\u{2325}\u{2318}Z) tries again.")
        }
        guard !message.isEmpty else { return }
        notice = Notice(title: "Some notes weren\u{2019}t reverted", message: message.joined(separator: " "))
    }

    /// Read errors that say a file no longer holds text Hanji wrote: it's gone, or
    /// isn't UTF-8 any more.
    private static let notOurText: Set<CocoaError.Code> =
        [.fileReadNoSuchFile, .fileReadInapplicableStringEncoding, .fileReadCorruptFile]

    /// Rewrite every link to the notes `url` → `newURL` moved (one note, or every
    /// note under a folder), announcing how many changed. `before`: every
    /// note's path before the move, in file order.
    private func rewriteLinks(from url: URL, to newURL: URL, before: [String]) -> [RewrittenNote] {
        guard let v = vault else { return [] }
        let result = Self.rewriteLinks(in: v, from: url, to: newURL, before: before)
        if let message = result.message { announce(message) }
        return result.notes
    }

    private struct LinkUpdates {
        var notes: [RewrittenNote] = []
        var count = 0
        var message: String? {
            count == 0 ? nil : "Updated \(count) link\(count == 1 ? "" : "s") in \(notes.count) note\(notes.count == 1 ? "" : "s")"
        }
    }

    private static func rewriteLinks(in v: Vault, from url: URL, to newURL: URL, before: [String]) -> LinkUpdates {
        func relativePath(of file: URL) -> String { Self.relativePath(of: file, in: v.root) }
        let afterFiles = (try? v.markdownFiles()) ?? []
        let after = afterFiles.map { relativePath(of: $0.url) }
        let oldRel = relativePath(of: url), newRel = relativePath(of: newURL)
        var moves: [String: String] = [:]
        for path in after {
            if path == newRel { moves[oldRel] = path }
            else if path.hasPrefix(newRel + "/") { moves[oldRel + path.dropFirst(newRel.count)] = path }
        }
        guard !moves.isEmpty else { return LinkUpdates() }
        // Every form of link to a note contains its file name, so a note without
        // one of the names can't link to them — skip it without parsing.
        let names = Set(moves.keys.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension })
        var rewritten: [RewrittenNote] = []
        var count = 0
        for file in afterFiles {
            guard let text = try? v.read(file),
                  names.contains(where: { text.range(of: $0, options: .caseInsensitive) != nil }) else { continue }
            let result = LinkRewrite.rewrite(text, moves: moves, before: before, after: after)
            guard result.count > 0,
                  (try? v.read(file))?.utf8.elementsEqual(text.utf8) == true,
                  (try? v.write(result.text, to: file)) != nil else { continue }
            rewritten.append((file.url, text, result.text))
            count += result.count
        }
        return LinkUpdates(notes: rewritten, count: count)
    }

    /// A short message for the status bar ("Updated 3 links in 2 notes"),
    /// cleared after a few seconds.
    @Published public private(set) var status: String?
    private var statusClear: DispatchWorkItem?

    private func announce(_ message: String) {
        status = message
        statusClear?.cancel()
        let clear = DispatchWorkItem { [weak self] in self?.status = nil }
        statusClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: clear)
    }

    /// Turn the unlinked mention at `range` in `sourcePath` into a link to
    /// `targetPath` — `[[Name|text]]` when the text's case differs, path form
    /// when another note shares the name. Writes nothing (false) when that
    /// range no longer holds such a mention. Undoable like a replace.
    public func linkMention(sourcePath: String, range: Range<Int>, targetPath: String) -> Bool {
        guard let v = vault, let url = urlInsideVault(sourcePath) else { return false }
        settleSaves()
        let file = MarkdownFile(url: url)
        let name = ((targetPath as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let text = try? v.read(file), Mentions.unlinked(of: name, in: text).contains(range) else { return false }
        let ns = text as NSString
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        let shown = ns.substring(with: nsRange)
        let paths = files.map { relativePath(of: $0.url) }
        let target = LinkTarget.resolve(name, in: paths) == targetPath ? name : String(targetPath.dropLast(3))
        let updated = ns.replacingCharacters(in: nsRange, with: shown == target ? "[[\(target)]]" : "[[\(target)|\(shown)]]")
        guard (try? v.write(updated, to: file)) != nil else { return false }
        record(.replaced([(url, text, updated)]))
        reloadTree()
        return true
    }

    // MARK: - Vault-wide find & replace

    /// One file's share of a pending replace — drives the confirmation list.
    public struct ReplacePreviewRow: Identifiable {
        public let file: MarkdownFile
        public let count: Int
        public var id: URL { file.url }
    }

    public struct VaultReplaceSummary: Equatable {
        public let files: Int
        public let occurrences: Int
        public static let none = VaultReplaceSummary(files: 0, occurrences: 0)
    }

    /// What a replace would touch, without writing anything — the caller shows
    /// this before asking to go ahead.
    public func previewReplaceInVault(find: String, caseSensitive: Bool) -> [ReplacePreviewRow] {
        guard !find.isEmpty, let vault else { return [] }
        var rows: [ReplacePreviewRow] = []
        for file in (try? vault.markdownFiles()) ?? [] {
            guard let text = try? vault.read(file) else { continue }
            let hits = TextReplace.count(of: find, in: text, caseSensitive: caseSensitive)
            if hits > 0 { rows.append(ReplacePreviewRow(file: file, count: hits)) }
        }
        return rows.sorted { $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending }
    }

    /// Replace across every note in the vault.
    ///
    /// The open note's unsaved edits are flushed first so they take part rather
    /// than being clobbered by the rewrite, and `reloadTree()` afterwards lets the
    /// existing reconcile path refresh open tabs (dirty ones raise the usual
    /// conflict banner instead of losing work).
    @discardableResult
    public func replaceInVault(find: String, with replacement: String,
                               caseSensitive: Bool) -> VaultReplaceSummary {
        guard !find.isEmpty, let vault else { return .none }
        settleSaves()
        var restore: [(url: URL, previous: String, replaced: String)] = []
        var occurrences = 0
        for file in (try? vault.markdownFiles()) ?? [] {
            guard let text = try? vault.read(file) else { continue }
            let hits = TextReplace.count(of: find, in: text, caseSensitive: caseSensitive)
            guard hits > 0,
                  let updated = TextReplace.apply(find, with: replacement, in: text,
                                                  caseSensitive: caseSensitive),
                  (try? vault.write(updated, to: file)) != nil
            else { continue }
            restore.append((file.url, text, updated))
            occurrences += hits
        }
        // Nothing written: leave the undo stack alone so a later ⌥⌘Z doesn't
        // revert some unrelated earlier operation.
        guard !restore.isEmpty else { return .none }
        record(.replaced(restore))
        reloadTree()
        return VaultReplaceSummary(files: restore.count, occurrences: occurrences)
    }

    /// Create an empty note (auto-named) in `folder` (vault root when nil) and open it.
    @discardableResult
    public func newNote(inFolder folder: URL? = nil, name: String? = nil) -> URL? {
        guard let v = vault, let url = try? v.createNote(inFolder: folder, name: name) else { return nil }
        acceptCreation(url, directory: false, in: v)
        return url
    }

    @discardableResult
    public func newFolder(inFolder folder: URL? = nil, name: String? = nil) -> URL? {
        guard let v = vault, let url = try? v.createFolder(inFolder: folder, name: name) else { return nil }
        acceptCreation(url, directory: true, in: v)
        return url
    }

    /// UI path. Create the final name directly, without a temporary note and a
    /// vault-wide link rewrite. A late completion belongs only to its vault.
    public func createItem(inFolder folder: URL?, name: String, directory: Bool,
                           completion: @escaping (URL) -> Void) {
        guard let v = vault, !relocating, !creatingItem else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.hasPrefix("."), !title.contains("/"), !title.utf8.contains(0) else {
            notice = Notice(title: "Invalid name", message: VaultError.invalidName.localizedDescription)
            return
        }
        let session = vaultSession
        creatingItem = true
        fileQueue.async { [weak self] in
            let result = Result<URL, Error> {
                let parent = (folder ?? v.root).resolvingSymlinksInPath().standardizedFileURL.path
                let root = v.root.resolvingSymlinksInPath().standardizedFileURL.path
                guard parent == root || parent.hasPrefix(root == "/" ? "/" : root + "/"),
                      FileManager.default.fileExists(atPath: parent) else { throw VaultError.invalidName }
                return try directory ? v.createFolder(inFolder: folder, name: title)
                                     : v.createNote(inFolder: folder, name: title)
            }
            DispatchQueue.main.async {
                guard let self, self.vaultSession == session else { return }
                self.creatingItem = false
                switch result {
                case .success(let url):
                    self.acceptCreation(url, directory: directory, in: v)
                    completion(url)
                case .failure(let error):
                    self.notice = Notice(title: directory ? "Couldn’t create folder" : "Couldn’t create note",
                                         message: error.localizedDescription)
                }
            }
        }
    }

    private func acceptCreation(_ url: URL, directory: Bool, in vault: Vault) {
        record(.created(url))
        listingsMade += 1
        let node = FileNode(url: url, isDirectory: directory, children: directory ? [] : nil)
        let components = relativePath(of: url).split(separator: "/").dropLast()
        Self.insert(node, under: components, into: &tree, sort: treeSort)
        if !directory {
            let file = MarkdownFile(url: url)
            if !files.contains(file) {
                let index = files.firstIndex { $0.url.path > url.path } ?? files.endIndex
                files.insert(file, at: index)
            }
            if let pane = activePane {
                // The old buffer remains open, so its save can finish off the UI thread.
                if let old = liveBuffer { saves.autosave(old, in: vault) }
                if let existing = pane.tabs.first(where: { $0.file.url.standardizedFileURL == url.standardizedFileURL }) {
                    pane.activeTabID = existing.id
                    hydrate(from: existing)
                } else {
                    var tab = OpenTab(file: file, text: "")
                    if let shared = openBuffers().first(where: { $0.file == file }) { tab.buffer = shared }
                    pane.tabs.append(tab)
                    pane.activeTabID = tab.id
                    hydrate(from: tab)
                }
            }
        }
        scheduleReindex()
    }

    /// Keep the changed branch visible immediately. The watcher reconciles
    /// exact timestamps in the background for date-sorted vaults.
    private static func insert(_ node: FileNode, under path: ArraySlice<Substring>,
                               into nodes: inout [FileNode], sort: TreeSort) {
        if let component = path.first {
            guard let i = nodes.firstIndex(where: { $0.isDirectory && $0.name == component }),
                  nodes[i].children != nil else { return }
            insert(node, under: path.dropFirst(), into: &nodes[i].children!, sort: sort)
            return
        }
        guard !nodes.contains(where: { $0.url.standardizedFileURL == node.url.standardizedFileURL }) else { return }
        let index = nodes.firstIndex { other in
            if other.isDirectory != node.isDirectory { return node.isDirectory }
            if !node.isDirectory {
                switch sort {
                case .createdDesc, .modifiedDesc: return true
                case .createdAsc, .modifiedAsc: return false
                default: break
                }
            }
            return node.name.localizedCaseInsensitiveCompare(other.name) == (sort == .nameDesc ? .orderedDescending : .orderedAscending)
        }
        nodes.insert(node, at: index ?? nodes.endIndex)
    }

    public enum Relocation {
        case rename(String)
        case move(URL)
    }

    /// UI entry point. Keep the paths stable until saves land, then serialize
    /// disk work with creation. FSEvents during the move are replayed by a
    /// full background refresh once the tabs point at their new locations.
    public func relocate(_ url: URL, _ action: Relocation, completion: @escaping (URL?) -> Void = { _ in }) {
        guard let v = vault, !creatingItem, !relocating else {
            announce("Please wait for the current file operation")
            return
        }
        relocating = true
        listingsMade += 1
        for note in openBuffers() { saves.autosave(note, in: v) }
        saves.afterPendingWrites { [weak self] in
            guard let self else { return }
            guard !self.openBuffers().contains(where: { $0.isDirty || $0.externalConflict != nil || $0.missingOnDisk }) else {
                self.relocating = false
                self.announce("Resolve unsaved changes before moving notes")
                self.reloadAfterDiskChange(nil)
                completion(nil)
                return
            }
            let followers = self.tabsFollowing(url)
            self.fileQueue.async {
                let result = Result<(URL, LinkUpdates), Error> {
                    let before = try v.markdownFiles().map { Self.relativePath(of: $0.url, in: v.root) }
                    let dest: URL
                    switch action {
                    case .rename(let name): dest = try v.rename(url, to: name)
                    case .move(let folder): dest = try v.move(url, into: folder)
                    }
                    guard dest.standardizedFileURL != url.standardizedFileURL else { return (dest, LinkUpdates()) }
                    return (dest, Self.rewriteLinks(in: v, from: url, to: dest, before: before))
                }
                DispatchQueue.main.async {
                    var destination: URL?
                    switch result {
                    case .success(let (dest, updates)):
                        destination = dest
                        if dest.standardizedFileURL != url.standardizedFileURL {
                            switch action {
                            case .rename: self.record(.renamed(from: url, to: dest, links: updates.notes))
                            case .move: self.record(.moved(from: url, to: dest, links: updates.notes))
                            }
                            self.retarget(followers, to: dest)
                            self.retargetHistory(from: url, to: dest)
                            let buffers = self.openBuffers()
                            for change in updates.notes {
                                guard let note = buffers.first(where: { $0.file.url == change.url }) else { continue }
                                let previous = note.text
                                self.saves.diskHolds(change.replaced, for: note, byOthers: false)
                                self.keepPlaces(in: note, from: previous)
                            }
                            self.refreshLive()
                            if let message = updates.message { self.announce(message) }
                        }
                    case .failure(VaultError.cannotMoveIntoItself): break
                    case .failure(let error):
                        self.notice = Notice(title: "File operation failed", message: error.localizedDescription)
                    }
                    self.relocating = false
                    self.reloadAfterDiskChange(nil)
                    completion(destination)
                }
            }
        }
    }

    /// Rename a note or folder; if the open note was renamed, keep it open.
    @discardableResult
    public func rename(_ url: URL, to newName: String) throws -> URL {
        guard let v = vault else { throw VaultError.invalidName }
        settleSaves()
        // Resolve which tabs follow `url` BEFORE the rename, while the file still
        // exists and stat(2) can compare inodes reliably — including every open
        // note inside a renamed folder.
        let followers = tabsFollowing(url)
        let before = files.map { relativePath(of: $0.url) }
        let newURL = try v.rename(url, to: newName)
        if newURL.standardizedFileURL != url.standardizedFileURL {
            let links = rewriteLinks(from: url, to: newURL, before: before)
            record(.renamed(from: url, to: newURL, links: links))
            retarget(followers, to: newURL)
            retargetHistory(from: url, to: newURL)
        }
        reloadTree()
        return newURL
    }

    /// Rename a note from its inline title, which goes back to the note's name
    /// when the new one can't be used — so say why.
    public func renameFromTitle(_ url: URL, to newName: String) {
        do { try rename(url, to: newName) } catch {
            notice = Notice(title: "Couldn\u{2019}t rename note", message: error.localizedDescription)
        }
    }

    /// Move a note or folder into another folder; if the moved note is open in a
    /// tab, update that tab in place (no duplicate/stale tab).
    @discardableResult
    public func move(_ url: URL, into folder: URL) throws -> URL {
        guard let v = vault else { throw VaultError.invalidName }
        settleSaves()
        let followers = tabsFollowing(url)   // before the move, while inodes are valid
        let before = files.map { relativePath(of: $0.url) }
        let newURL = try v.move(url, into: folder)
        if newURL.standardizedFileURL != url.standardizedFileURL {
            let links = rewriteLinks(from: url, to: newURL, before: before)
            record(.moved(from: url, to: newURL, links: links))
            retarget(followers, to: newURL)
            retargetHistory(from: url, to: newURL)
        }
        reloadTree()
        return newURL
    }

    /// Move a note or folder to the Trash, closing its tabs. Their edits are
    /// saved first, so the copy in the Trash is the latest one; if a save fails,
    /// nothing is deleted.
    public func delete(_ url: URL) {
        guard !relocating else { return }
        guard let v = vault else { return }
        settleSaves()
        let followers = tabsFollowing(url)
        for f in followers {
            guard let tab = f.pane.tabs.first(where: { $0.id == f.tabID }) else { continue }
            if !saves.save(tab.buffer, in: v) {
                if notice == nil {
                    notice = Notice(title: "Not moved to the Trash",
                                    message: "\u{201C}\(tab.file.name)\u{201D} has edits that couldn\u{2019}t be saved yet, so Hanji left it where it is.")
                }
                return
            }
        }
        if let trashed = try? v.delete(url) {
            removeShortcuts(at: relativePath(of: url))
            record(.trashed(original: url, trashed: trashed))
            for f in followers { removeTab(f.tabID, in: f.pane) }
            for pane in Array(panes) { closePaneIfEmpty(pane) }
        }
        reloadTree()
    }

    /// Duplicate a note or folder next to the original.
    @discardableResult
    public func duplicate(_ url: URL) -> URL? {
        guard let v = vault, let copy = try? v.duplicate(url) else { return nil }
        record(.copied(copy))
        reloadTree()
        return copy
    }

    /// Copy external `.md` files into `folder` (vault root when nil); returns the new URLs.
    @discardableResult
    public func importNotes(_ sources: [URL], into folder: URL? = nil) -> [URL] {
        guard let v = vault else { return [] }
        var imported: [URL] = []
        for source in sources {
            if let url = try? v.importNote(from: source, into: folder) {
                record(.copied(url))
                imported.append(url)
            }
        }
        if !imported.isEmpty { reloadTree() }
        return imported
    }

    // MARK: - Note operations (used by WorkspaceActions)

    /// `relativePath` resolved under the vault, or nil if it climbs out of it.
    /// These paths come from vault content (a periodic-notes folder, a template
    /// path), so a shared vault must not be able to point them elsewhere.
    private func urlInsideVault(_ relativePath: String) -> URL? {
        guard let root = vaultRoot?.standardizedFileURL else { return nil }
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return url.path.hasPrefix(prefix) ? url : nil
    }

    public func noteExists(relativePath: String) -> Bool {
        guard let url = urlInsideVault(relativePath) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func readNote(relativePath: String) -> String? {
        guard let url = urlInsideVault(relativePath) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    public func createNote(relativePath: String, text: String, cursorOffset: Int?) {
        guard let url = urlInsideVault(relativePath), let v = vault else { return }
        // Creating over an existing note (Templater's save panel can confirm
        // "Replace") sends the old one to the Trash first — ⌥⌘Z brings it back.
        // An autosave of it still in flight lands first, not in the middle.
        saves.settle()
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let trashed = try v.writeReplacing(text, to: MarkdownFile(url: url)) {
                record(.trashed(original: url, trashed: trashed))
            }
        } catch {
            var message = "Hanji couldn\u{2019}t write \u{201C}\(url.lastPathComponent)\u{201D}: \(error.localizedDescription)"
            if case VaultError.leftInTrash(let trashed, _) = error {
                record(.trashed(original: url, trashed: trashed))
                message += " The note that was there is in the Trash, at \(trashed.path). Undo File Operation (\u{2325}\u{2318}Z) puts it back."
            }
            notice = Notice(title: "Couldn\u{2019}t create note", message: message)
            reloadTree()
            return
        }
        reloadTree()
        pendingCursorOffset = cursorOffset                  // last: the reload may show another tab
    }

    public func openNote(relativePath: String, newTab: Bool = false) {
        guard let root = vaultRoot else { return }
        let target = root.appendingPathComponent(relativePath).standardizedFileURL
        if let f = files.first(where: { $0.url.standardizedFileURL == target }) { open(f, newTab: newTab); return }
        if let v = vault { files = (try? v.markdownFiles()) ?? files }
        if let f = files.first(where: { $0.url.standardizedFileURL == target }) { open(f, newTab: newTab) }
    }

    /// Missing-note banner, "Save again": write the note back where it was.
    public func restoreMissingNote() {
        guard missingOnDisk, let note = liveBuffer, let vault else { return }
        try? FileManager.default.createDirectory(at: note.file.url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard saves.writeBack(note, in: vault) else { return }
        reloadTree()
    }

    /// Missing-note banner, "Close without saving": drop the edits and the tab.
    public func closeMissingNote() {
        guard missingOnDisk, let buffer = liveBuffer else { return }
        closeTabs(of: buffer)                     // in every pane: the note is gone
        for pane in Array(panes) { closePaneIfEmpty(pane) }
    }

    // MARK: - Conflict resolution

    /// Conflict banner: discard my unsaved edits and take the on-disk version.
    public func resolveConflictReloadingDisk() {
        guard let vault, let note = liveBuffer else { return }
        saves.takeDiskVersion(note, in: vault)
    }

    /// Conflict banner: keep my edits and write them over the on-disk version.
    public func resolveConflictKeepingMine() {
        guard let vault, let note = liveBuffer else { return }
        saves.keepMine(note, in: vault)
    }
}

/// Settings ▸ Appearance ▸ Theme.
public enum AppearanceTheme: String, CaseIterable {
    case system, light, dark

    /// The appearance to force on the app, or nil to follow the system.
    public var appearanceName: NSAppearance.Name? {
        switch self {
        case .system: return nil
        case .light: return .aqua
        case .dark: return .darkAqua
        }
    }
}
