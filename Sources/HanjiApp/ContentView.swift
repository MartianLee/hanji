import SwiftUI
import AppKit
import AppCore
import EditorEngine
import ExtensionSDK
import VaultKit
import MarkdownCore

struct ContentView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var pluginManager: PluginManager
    @EnvironmentObject var uiState: UIState

    @State private var treeSelection = Set<URL>()
    @State private var renameTarget: FileNode?
    @State private var renameText = ""
    @FocusState private var renameFieldFocused: Bool
    @State private var deleteTargets: [FileNode] = []
    @State private var fileErrorMessage: String?
    @State private var filterText = ""

    var body: some View {
        Group {
            if appState.vaultRoot == nil {
                WelcomeView(onOpen: openVault, onOpenRecent: openRecent)
            } else {
                splitView
            }
        }
        .overlay { paletteOverlay }
        .sheet(item: $uiState.creation) { request in
            CreateItemSheet(request: request) { name in
                uiState.creation = nil
                filterText = ""
                appState.createItem(inFolder: request.folder, name: name, directory: request.directory) { url in
                    if request.directory {
                        expandAncestors(of: url)
                        treeSelection = [url]
                    }
                }
            }
        }
        .onChange(of: appState.vaultRoot) { _, _ in uiState.creation = nil }
        .sheet(item: $uiState.history) { HistoryView(scope: $0).id($0) }
        // On the window's content, not the file sidebar, which can be hidden (⌘B).
        .alert("Couldn\u{2019}t complete", isPresented: Binding(get: { fileErrorMessage != nil },
                                                                set: { if !$0 { fileErrorMessage = nil } })) {
            Button("OK", role: .cancel) { fileErrorMessage = nil }
        } message: {
            Text(fileErrorMessage ?? "")
        }
        .alert(appState.notice?.title ?? "", isPresented: Binding(get: { appState.notice != nil },
                                                                  set: { if !$0 { appState.notice = nil } })) {
            Button("OK", role: .cancel) { appState.notice = nil }
        } message: {
            Text(appState.notice?.message ?? "")
        }
        .modifier(HiddenToolbarTitle())
    }

    /// The note's own title sits right below, so the toolbar doesn't repeat a
    /// window title; the window keeps it for the Window menu and Mission Control.
    /// macOS 14 has no way to drop it from the toolbar alone, so it stays there.
    private struct HiddenToolbarTitle: ViewModifier {
        func body(content: Content) -> some View {
            if #available(macOS 15, *) { content.toolbar(removing: .title) } else { content }
        }
    }

    @ViewBuilder private var splitView: some View {
        // Two columns until a plugin contributes a right-sidebar panel (and the
        // user hasn't collapsed it), then three.
        if pluginManager.sidebar.isEmpty || !uiState.rightSidebarVisible {
            NavigationSplitView(columnVisibility: leftColumn(threeColumn: false)) { fileListPane } detail: { editorPane }
        } else {
            NavigationSplitView(columnVisibility: leftColumn(threeColumn: true)) {
                fileListPane
            } content: { editorPane } detail: { sidebarPane }
        }
    }

    private var modeTabs: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: openVault) {
                HStack {
                    Image(systemName: "folder")
                    Text(appState.vaultRoot?.lastPathComponent ?? "Hanji").font(.headline).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open vault folder")
            Picker("Sidebar", selection: $uiState.sidebarMode) {
                Text("Files").tag(SidebarMode.files)
                Text("Search vault").tag(SidebarMode.search)
            }.pickerStyle(.segmented).labelsHidden().help("Search vault (⇧⌘F)")
        }
        .padding(12)
        .background(Color(nsColor: EditorPalette.sidebar))
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Menu {
                if let url = appState.selectedFile?.url {
                    favoriteAction(appState.relativePath(of: url))
                    Divider()
                }
                shortcutEntries(appState.favoriteNotes)
            } label: { shortcutLabel("Favorites", icon: "star") }
            .disabled(appState.selectedFile == nil && appState.favoriteNotes.isEmpty)
            Menu { shortcutEntries(appState.recentNotes) } label: {
                shortcutLabel("Recent notes", icon: "clock")
            }.disabled(appState.recentNotes.isEmpty)
            if let daily = pluginManager.dailyNotes {
                Button { daily.openDailyNote(on: Date()) } label: {
                    shortcutLabel("Daily note", icon: "calendar", isMenu: false)
                }
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(nsColor: EditorPalette.sidebar))
    }

    private func shortcutLabel(_ title: LocalizedStringKey, icon: String, isMenu: Bool = true) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).frame(width: 18).accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
            if isMenu {
                Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .frame(height: 28)
        .contentShape(Rectangle())
    }

    private func favoriteAction(_ path: String) -> some View {
        Button(appState.favoriteNotes.contains(path) ? "Remove from Favorites" : "Add to Favorites") {
            appState.toggleFavorite(path)
        }
    }

    private func shortcutEntries(_ paths: [String]) -> some View {
        ForEach(paths, id: \.self) { path in
            Button(path) { appState.openShortcut(path) }
        }
    }

    /// The left column's visibility, driven by ⌘B (uiState.leftSidebarVisible) and
    /// kept in step when the system's own sidebar button hides or shows it.
    /// Hidden leaves the editor alone, or the editor and the right panel.
    private func leftColumn(threeColumn: Bool) -> Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { uiState.leftSidebarVisible ? .all : (threeColumn ? .doubleColumn : .detailOnly) },
            set: { uiState.leftSidebarVisible = !($0 == .detailOnly || ($0 == .doubleColumn && threeColumn)) })
    }

    @ViewBuilder private var fileListPane: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                modeTabs
                Divider()
                if uiState.sidebarMode == .search {
                    SearchPanelView()
                } else {
                    shortcuts
                    Divider()
                    filterField
                    List(selection: $treeSelection) {
                        treeRows(visibleTree)
                    }
                    .environment(\.defaultMinListRowHeight, 29)
                    .tint(Color(nsColor: EditorPalette.accent))
                    .scrollContentBackground(.hidden)
                    .background(Color(nsColor: EditorPalette.sidebar))
                    Divider()
                    // Obsidian-style bottom-left shortcut into Settings.
                    HStack {
                        SettingsLink {
                            Image(systemName: "gearshape")
                                .imageScale(.medium)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Settings")
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: EditorPalette.sidebar))
                }
            }
            .contextMenu {
                // Right-click on empty tree space: create at the vault root.
                Button("New Note") { newNote(in: nil) }
                Button("New Folder") { newFolder(in: nil) }
            }
            .dropDestination(for: URL.self) { urls, _ in
                handleDrop(urls, into: appState.vaultRoot)   // empty space = vault root
            }
            .onChange(of: treeSelection) { _, sel in
                // Single-selecting a file opens it (multi-select doesn't).
                guard sel.count == 1, let url = sel.first,
                      appState.selectedFile?.url.standardizedFileURL != url.standardizedFileURL,
                      let f = appState.files.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL })
                else { return }
                appState.open(f)
            }
            .onChange(of: appState.selectedFile, initial: true) { _, file in
                // Auto-reveal the active note (opened via ⌘O, a command, or the
                // launch auto-open — `initial` catches a note opened before the
                // view appeared).
                guard let url = file?.url else { return }
                reveal(url, with: proxy)
            }
        }
        .navigationTitle(appState.vaultRoot?.lastPathComponent ?? "Hanji")
        // Keep the vault picker and both search modes legible.
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 400)
        .toolbar {
            ToolbarItemGroup {
                Button(action: { newNote(in: targetFolder) }) { Image(systemName: "square.and.pencil") }
                    .disabled(appState.creatingItem)
                    .help("New note")
                Menu {
                    Button("New Folder") { newFolder(in: targetFolder) }
                    sortMenu
                    Button("Open Vault…", action: openVault)
                } label: { Image(systemName: "ellipsis.circle") }.help("File options")
            }
        }
        .alert("Move to Trash?", isPresented: Binding(get: { !deleteTargets.isEmpty },
                                                      set: { if !$0 { deleteTargets = [] } })) {
            Button("Move to Trash", role: .destructive) {
                deleteTargets.forEach { appState.delete($0.url) }
                deleteTargets = []
            }
            Button("Cancel", role: .cancel) { deleteTargets = [] }
        } message: {
            Text(deleteTargets.count == 1
                 ? "\u{201C}\(displayName(deleteTargets[0]))\u{201D} will be moved to the Trash."
                 : "\(deleteTargets.count) items will be moved to the Trash.")
        }
    }

    /// Recursive tree rows with controlled folder expansion (so auto-reveal can
    /// programmatically expand ancestors). AnyView breaks the recursive opaque type.
    @ViewBuilder private func treeRows(_ nodes: [FileNode]) -> some View {
        ForEach(nodes) { node in
            if node.isDirectory {
                DisclosureGroup(isExpanded: expansionBinding(node.url)) {
                    AnyView(treeRows(node.children ?? []))
                } label: {
                    treeRow(node)
                }
            } else {
                treeRow(node)
            }
        }
    }

    @ViewBuilder private func treeRow(_ node: FileNode) -> some View {
        if renameTarget?.url == node.url {
            // Inline rename: edit in place; ⏎ commits, Esc cancels, blur commits.
            TextField(displayName(node), text: $renameText)
                .textFieldStyle(.plain)
                .focused($renameFieldFocused)
                .onSubmit { commitRename() }
                .onExitCommand { renameTarget = nil }
                .onAppear {
                    // Asynchronously, after the List has settled, so the field
                    // actually receives the keyboard focus.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { renameFieldFocused = true }
                }
                .onChange(of: renameFieldFocused) { _, focused in
                    if !focused && renameTarget != nil { commitRename() }
                }
        } else {
            Label {
                Text(displayName(node)).lineLimit(1)
            } icon: {
                Image(systemName: node.isDirectory ? "folder" : "doc.text")
                    .imageScale(.small).foregroundStyle(.secondary)
            }
                .contextMenu { contextMenu(for: node) }
                .draggable(node.url)
                .overlay {
                    if !node.isDirectory {
                        TabDragAnchor(.file(node.url) { treeSelection = [node.url] })
                    }
                }
                .dropDestination(for: URL.self) { urls, _ in
                    // Dropping on a folder moves into it; on a file, into its parent.
                    handleDrop(urls, into: node.isDirectory ? node.url : node.url.deletingLastPathComponent())
                }
        }
    }

    private func commitRename() {
        guard let target = renameTarget else { return }
        renameTarget = nil
        // Keep the current name for empty or unchanged input.
        guard !renameText.trimmingCharacters(in: .whitespaces).isEmpty,
              renameText != displayName(target) else { return }
        appState.relocate(target.url, .rename(renameText)) { url in
            if let url { treeSelection = [url] }
        }
    }

    /// Expand every ancestor folder of `url` so its row is visible.
    private func expandAncestors(of url: URL) {
        guard let root = appState.vaultRoot else { return }
        let rootPath = root.standardizedFileURL.path
        var dir = url.deletingLastPathComponent()
        while dir.standardizedFileURL.path.hasPrefix(rootPath), dir.standardizedFileURL.path != rootPath {
            uiState.expandedFolders.insert(dir)
            dir = dir.deletingLastPathComponent()
        }
    }

    /// Filter box above the tree: fuzzy match on names; folders with matching
    /// descendants stay visible and everything is force-expanded while filtering.
    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).imageScale(.small)
            TextField("Filter by filename", text: $filterText)
                .textFieldStyle(.plain)
                .font(.callout)
            if !filterText.isEmpty {
                Button { filterText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(nsColor: EditorPalette.sidebar))
    }

    private var visibleTree: [FileNode] {
        filterText.isEmpty ? appState.tree : filteredNodes(appState.tree)
    }

    private func filteredNodes(_ nodes: [FileNode]) -> [FileNode] {
        nodes.compactMap { node in
            if node.isDirectory {
                let kids = filteredNodes(node.children ?? [])
                if !kids.isEmpty {
                    var pruned = node
                    pruned.children = kids
                    return pruned
                }
                return FuzzyFilter.score(filterText, node.name) != nil ? node : nil
            }
            return FuzzyFilter.score(filterText, displayName(node)) != nil ? node : nil
        }
    }

    private func expansionBinding(_ url: URL) -> Binding<Bool> {
        Binding(get: { !filterText.isEmpty || uiState.expandedFolders.contains(url) },
                set: { expanded in
                    if expanded { uiState.expandedFolders.insert(url) } else { uiState.expandedFolders.remove(url) }
                })
    }

    /// Expand the note's ancestor folders, select it, and scroll it into view.
    private func reveal(_ url: URL, with proxy: ScrollViewProxy) {
        expandAncestors(of: url)
        if treeSelection != [url] { treeSelection = [url] }
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(url) } }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: $appState.treeSort) {
                Text("File name (A \u{2192} Z)").tag(TreeSort.nameAsc)
                Text("File name (Z \u{2192} A)").tag(TreeSort.nameDesc)
                Text("Modified (new \u{2192} old)").tag(TreeSort.modifiedDesc)
                Text("Modified (old \u{2192} new)").tag(TreeSort.modifiedAsc)
                Text("Created (new \u{2192} old)").tag(TreeSort.createdDesc)
                Text("Created (old \u{2192} new)").tag(TreeSort.createdAsc)
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort by", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort order")
    }

    @ViewBuilder private func contextMenu(for node: FileNode) -> some View {
        let targets = bulkTargets(including: node)
        if targets.count > 1 {
            Button("Move \(targets.count) Items to\u{2026}") { uiState.palette = .moveTo }
            Button("Delete \(targets.count) Items\u{2026}") { deleteTargets = targets }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url)) }
        } else {
            if node.isDirectory {
                Button("New Note") { newNote(in: node.url) }
                Button("New Folder") { newFolder(in: node.url) }
                Divider()
            }
            if !node.isDirectory {
                // Look the note up when the item is chosen, not here: SwiftUI builds
                // every row's menu each time the view updates — every keystroke —
                // and a lookup per row made typing crawl in a big vault.
                favoriteAction(appState.relativePath(of: node.url))
                Button("Open in New Tab") {
                    let url = node.url.standardizedFileURL
                    if let f = appState.files.first(where: { $0.url.standardizedFileURL == url }) { appState.open(f, newTab: true) }
                }
                Divider()
            }
            if !node.isDirectory { Button("Version History\u{2026}") { uiState.history = .note(appState.relativePath(of: node.url)) } }
            Button("Rename") { startRename(node) }
            Button("Duplicate") { _ = appState.duplicate(node.url) }
            Button("Move to\u{2026}") { treeSelection = [node.url]; uiState.palette = .moveTo }
            Button("Delete\u{2026}") { deleteTargets = [node] }
            Divider()
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
            if !node.isDirectory {
                Button("Copy Hanji Link") {
                    let link = HanjiLink(.open(note: appState.relativePath(of: node.url), place: nil), vault: appState.vaultRoot?.lastPathComponent)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link.url.absoluteString, forType: .string)
                }
            }
        }
    }

    /// When the right-clicked row is part of a multi-selection, act on all of it.
    private func bulkTargets(including node: FileNode) -> [FileNode] {
        guard treeSelection.contains(node.url), treeSelection.count > 1 else { return [node] }
        return treeSelection.compactMap { findNode($0, in: appState.tree) }
    }

    /// Folder that New note / New folder should target: the selected folder, the
    /// selected file's parent, or the vault root.
    private var targetFolder: URL? {
        guard treeSelection.count == 1, let sel = treeSelection.first,
              let node = findNode(sel, in: appState.tree) else { return nil }
        return node.isDirectory ? node.url : node.url.deletingLastPathComponent()
    }

    private func findNode(_ url: URL, in nodes: [FileNode]) -> FileNode? {
        for node in nodes {
            if node.url == url { return node }
            if let children = node.children, let hit = findNode(url, in: children) { return hit }
        }
        return nil
    }

    private func displayName(_ node: FileNode) -> String {
        node.isDirectory ? node.name : node.url.deletingPathExtension().lastPathComponent
    }


    private func newNote(in folder: URL?) {
        guard !appState.creatingItem else { return }
        uiState.creation = .init(folder: folder, directory: false)
    }

    private func newFolder(in folder: URL?) {
        guard !appState.creatingItem else { return }
        uiState.creation = .init(folder: folder, directory: true)
    }

    private func startRename(_ node: FileNode) {
        renameText = displayName(node)
        renameTarget = node
    }

    /// Move dragged vault items into `folder` (vault root when nil). Items from
    /// outside the vault are imported when they are `.md`, and ignored otherwise.
    private func handleDrop(_ urls: [URL], into folder: URL?) -> Bool {
        guard let root = appState.vaultRoot, let dest = folder ?? appState.vaultRoot else { return false }
        let rootPrefix = root.standardizedFileURL.path + "/"
        // Vault-internal items move; external `.md` files are imported (copied in).
        var internalURLs = urls.filter { $0.standardizedFileURL.path.hasPrefix(rootPrefix) }
        let externalNotes = urls.filter { !$0.standardizedFileURL.path.hasPrefix(rootPrefix)
                                          && $0.pathExtension.lowercased() == "md" }
        // Dragging a row that is part of a multi-selection moves the whole selection.
        if internalURLs.count == 1, let u = internalURLs.first,
           treeSelection.contains(u), treeSelection.count > 1 {
            internalURLs = Array(treeSelection)
        }
        var acted = false
        if !internalURLs.isEmpty { performMove(internalURLs, to: dest); acted = true }
        if !externalNotes.isEmpty { acted = !appState.importNotes(externalNotes, into: dest).isEmpty || acted }
        return acted
    }

    /// Move several items into `folder`, keeping the selection on the moved items.
    private func performMove(_ urls: [URL], to folder: URL) {
        func next(_ remaining: ArraySlice<URL>, _ selection: Set<URL>) {
            guard let url = remaining.first else {
                if !selection.isEmpty { treeSelection = selection }
                return
            }
            appState.relocate(url, .move(folder)) { dest in
                next(remaining.dropFirst(), dest.map { selection.union([$0]) } ?? selection)
            }
        }
        next(urls[...], [])
    }

    @ViewBuilder private var editorPane: some View {
        VStack(spacing: 0) {
            // A fresh HSplitView is built when going to 2 panes so the split lays
            // out 50/50 (adding a child to an existing HSplitView would leave the
            // new pane ~0 wide). That rebuild tears the previous editor's NSTextView
            // out of the window — safe only because the structural ops resign the
            // editor's first responder first (AppState.resignEditorFocus); a
            // first-responder text view removed mid-update hangs the app.
            if appState.panes.count > 1 {
                HSplitView {
                    ForEach(appState.panes) { pane in paneView(pane) }
                }
            } else if let pane = appState.panes.first {
                paneView(pane)
            }
            statusBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { appState.goBack() } label: { Image(systemName: "chevron.left").font(Self.navigationIcon) }
                    .help("Back (⌥⌘←)")
                    .disabled(!appState.canGoBack)
                Button { appState.goForward() } label: { Image(systemName: "chevron.right").font(Self.navigationIcon) }
                    .help("Forward (⌥⌘→)")
                    .disabled(!appState.canGoForward)
            }
            if let url = appState.selectedFile?.url {
                ToolbarItem(placement: .principal) {
                    let path = appState.relativePath(of: url)
                    Text((path as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: "  ›  "))
                        .lineLimit(1).truncationMode(.head).font(.callout).foregroundStyle(.secondary)
                        .help(path)
                }
            }
            // Pushes the rest to the trailing edge, where the window title used to.
            // Before macOS 26 — or built with an SDK older than 26 (Swift < 6.2),
            // which has no ToolbarSpacer — they stay next to Back/Forward.
            #if compiler(>=6.2)
            if #available(macOS 26, *) { ToolbarSpacer(.flexible) }
            #endif
            ToolbarItem {
                // As in Obsidian: the book switches to reading, the pencil back to editing.
                let reading = appState.isActiveTabReading
                Button {
                    if let id = appState.activeTabID { appState.toggleReading(id) }
                } label: {
                    Image(systemName: reading ? "pencil" : "book")
                }
                .help(reading ? "Edit (⌘E)" : "Reading mode (⌘E)")
                .disabled(appState.activeTabID == nil)
            }
            if appState.selectedFile != nil {
                ToolbarItem {
                    let problem = appState.externalConflict != nil || appState.missingOnDisk
                    let dirty = appState.isDirty
                    Label(problem ? "Needs attention" : dirty ? "Unsaved" : "Saved",
                          systemImage: problem ? "exclamationmark.triangle" : dirty ? "circle" : "checkmark")
                        .labelStyle(.titleAndIcon).font(.caption)
                        .foregroundStyle(problem ? Color.orange : Color(nsColor: EditorPalette.secondary))
                        .help("Save (⌘S)")
                }
            }
            ToolbarItem {
                Button { uiState.rightSidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.trailing")
                }
                .help("Toggle right sidebar (⌥⌘B)")
                .disabled(pluginManager.sidebar.isEmpty)
            }
        }
    }

    /// Back/Forward chevrons, smaller than the toolbar's default glyphs: they're
    /// used often but needn't outweigh the note's title below them.
    private static let navigationIcon = Font.system(size: 11, weight: .semibold)

    /// Settings ▸ Appearance ▸ Readable line length: the column width, or nil.
    private var readableWidth: CGFloat? {
        appState.readableLineLength ? CGFloat(AppState.readableLineWidth) : nil
    }

    @ViewBuilder private func paneView(_ pane: Pane) -> some View {
        let isActivePane = pane.id == appState.activePaneID
        VStack(spacing: 0) {
            TabBarView(pane: pane)
            if let tab = pane.tabs.first(where: { $0.id == pane.activeTabID }) {
                let fileURL = isActivePane ? (appState.selectedFile?.url ?? tab.file.url) : tab.file.url
                InlineTitleView(fileURL: fileURL, maxLineWidth: readableWidth,
                                font: EditorFonts.boldText(appState.textFont, size: 30),
                                isReadOnly: tab.isReading, rename: { appState.relocate($0, .rename($1)) }, enterBody: { appState.pendingCursorOffset = 0 },
                   onFocus: { appState.focusPane(pane.id) },
                   focusRequest: uiState.titleFocusToken, takesFocusRequests: isActivePane)
                if isActivePane, appState.externalConflict != nil {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("This note changed on disk.")
                        Spacer()
                        Button("Reload from disk") { appState.resolveConflictReloadingDisk() }
                        Button("Keep my edits") { appState.resolveConflictKeepingMine() }
                    }
                    .padding(8).background(Color.orange.opacity(0.15))
                }
                if isActivePane, tab.buffer.beforeOthers != nil {
                    let places = tab.buffer.placesChanged
                    HStack(spacing: 12) {
                        Image(systemName: "pencil.and.outline").foregroundStyle(.green)
                        Text("Another app changed this note in \(places == 1 ? "1 place" : "\(places) places").").lineLimit(1)
                        Spacer()
                        Button("Compare") { uiState.history = .note(appState.relativePath(of: tab.file.url)) }
                            .help("See what it was before")
                        Button("Next") { appState.showNextChangeByOthers() }.help("Go to the next change")
                        Button { appState.dismissChangesByOthers() } label: { Image(systemName: "xmark") }
                            .buttonStyle(.plain).help("Done looking").accessibilityLabel("Dismiss")
                    }
                    .padding(8).background(Color.green.opacity(0.12))
                }
                if isActivePane, appState.missingOnDisk {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("This note was moved or deleted on disk.")
                        Spacer()
                        Button("Close without saving") { appState.closeMissingNote() }
                        Button("Save again") { appState.restoreMissingNote() }
                    }
                    .padding(8).background(Color.orange.opacity(0.15))
                }
                MarkdownEditorView(
                    text: isActivePane ? $appState.activeText : .constant(tab.text), note: tab.buffer,
                    diskRevision: tab.buffer.diskRevision, beforeOthers: tab.buffer.beforeOthers,
                    renderers: appState.rendererRegistry, vaultRoot: appState.vaultRoot,
                    cursorOffset: $appState.pendingCursorOffset, fontSize: CGFloat(appState.fontSize),
                    lineHeight: CGFloat(appState.lineHeight), maxLineWidth: readableWidth,
                    textFont: appState.textFont, codeFont: appState.codeFont,
                    linkTargets: { appState.linkTargets },
                    // ⌘-click opens the link in a new tab, as in Obsidian.
                    onOpenLink: { appState.openLink($0, newTab: NSEvent.modifierFlags.contains(.command)) },
                    onOpenURL: { NSWorkspace.shared.open($0) },
                    onFocus: { appState.focusPane(pane.id) },
                    isLive: isActivePane,
                    onOpenTag: { uiState.search("#" + $0) },
                    onCaretMove: { appState.caretMoved(to: $0) },
                    isReading: tab.isReading,
                    jumpsToTop: isActivePane && appState.pendingJumpToTop,
                    jumpTopLine: isActivePane ? appState.pendingJumpTopLine : nil,
                    jumpTopDelta: isActivePane ? appState.pendingJumpTopDelta : 0,
                    onViewportTopChange: { appState.viewportMoved(top: $0, delta: $1, inTab: tab.id) },
                    notePreview: { appState.notePreview(for: $0) },
                    // A rebuilt editor (a relaunch, the panes changing) starts where its note was left.
                    startCaret: tab.position.caret, startTopLine: tab.position.top,
                    startTopDelta: tab.position.topDelta ?? 0,
                    // ↑ on the first line goes up into the title, as in Obsidian.
                    onLeaveTop: { appState.focusPane(pane.id); uiState.titleFocusToken += 1 })
                .opacity(isActivePane ? 1 : 0.92)
            } else if appState.vaultRoot != nil {
                emptyPage(pane)
            } else {
                Text("Open a vault, then select a note")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .overlay(alignment: .top) {
            if appState.isSplit && isActivePane {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
    }

    /// A pane with no note showing (a new tab, or every tab closed): ways in,
    /// with their shortcuts. Clicking the page makes its pane the active one.
    private func emptyPage(_ pane: Pane) -> some View {
        VStack(spacing: 10) {
            Text("No note is open").font(.title3).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                emptyPageRow("Command palette", "⌘P") { appState.focusPane(pane.id); uiState.palette = .commands }
                emptyPageRow("Open a note", "⌘O") { appState.focusPane(pane.id); uiState.palette = .files }
                emptyPageRow("New note", "⌘N") {
                    appState.focusPane(pane.id)
                    newNote(in: nil)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { appState.focusPane(pane.id) }
        .dropDestination(for: URL.self) { urls, _ in
            appState.dropNotes(urls, before: nil, in: pane)
        }
    }

    private func emptyPageRow(_ title: String, _ shortcut: String, action: @escaping () -> Void) -> some View {
        GridRow {
            Button(title, action: action).buttonStyle(.link)
            Text(shortcut).foregroundStyle(.tertiary)
        }
    }

    /// Thin footer bar with plugin status items (e.g. word count), and on the
    /// left a passing message from the app ("Updated 3 links in 2 notes").
    @ViewBuilder private var statusBar: some View {
        if appState.creatingItem || appState.status != nil || (appState.selectedFile != nil && !pluginManager.statusItems.isEmpty) {
            Divider()
            HStack(spacing: 12) {
                if appState.creatingItem {
                    ProgressView().controlSize(.small)
                    Text("Creating in vault…").font(.caption)
                } else if let status = appState.status {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                ForEach(pluginManager.statusItems) { item in
                    item.makeView()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
            .background(Color(nsColor: EditorPalette.sidebar))
        }
    }

    @ViewBuilder private var sidebarPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(pluginManager.sidebar) { contribution in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(contribution.title).font(.headline)
                        contribution.makeView()
                    }
                }
            }
            .padding()
        }
        .background(Color(nsColor: EditorPalette.sidebar))
        .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 320)
    }

    @ViewBuilder private var paletteOverlay: some View {
        if let mode = uiState.palette {
            ZStack(alignment: .top) {
                Color.black.opacity(0.15).ignoresSafeArea().onTapGesture { uiState.palette = nil }
                paletteView(for: mode).padding(.top, 80)
            }
        }
    }

    private func paletteView(for mode: PaletteMode) -> some View {
        switch mode {
        case .commands:
            return PaletteView(placeholder: "Run a command…",
                               items: pluginManager.commands.filter { $0.isAvailable() }.map { c in
                                   PaletteItem(id: c.id, title: c.title, subtitle: nil, action: c.run)
                               },
                               onClose: { uiState.palette = nil })
        case .files:
            return PaletteView(placeholder: "Go to file…",
                               items: appState.files.map { f in
                                   PaletteItem(id: f.url.path, title: f.name, subtitle: nil,
                                               action: { appState.open(f) })
                               },
                               onClose: { uiState.palette = nil })
        case .moveTo:
            return PaletteView(placeholder: "Move to folder…",
                               items: folderItems(),
                               onClose: { uiState.palette = nil })
        }
    }

    /// Items being moved by the Move to… palette: the tree selection, else the open note.
    private func moveTargets() -> [URL] {
        if !treeSelection.isEmpty { return Array(treeSelection) }
        if let f = appState.selectedFile { return [f.url] }
        return []
    }

    /// Every folder in the vault (root first), as Move to… destinations.
    private func folderItems() -> [PaletteItem] {
        guard let root = appState.vaultRoot else { return [] }
        let targets = moveTargets()
        guard !targets.isEmpty else { return [] }
        var items = [PaletteItem(id: root.path, title: root.lastPathComponent, subtitle: "vault root",
                                 action: { performMove(targets, to: root) })]
        func walk(_ nodes: [FileNode], prefix: String) {
            for node in nodes where node.isDirectory {
                let title = prefix + node.name
                items.append(PaletteItem(id: node.url.path, title: title, subtitle: nil,
                                         action: { [url = node.url] in performMove(targets, to: url) }))
                walk(node.children ?? [], prefix: title + "/")
            }
        }
        walk(appState.tree, prefix: "")
        return items
    }

    private func openRecent(_ url: URL) {
        appState.openVault(at: url)
    }

    private func openVault() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            appState.openVault(at: url)
        }
    }
}

/// Editable Obsidian-style inline title. Shows the file's name (no extension);
/// committing (Enter or blur) renames the file via `rename`. Resyncs whenever
/// the open file changes.
private struct InlineTitleView: View {
    let fileURL: URL
    /// Readable line length: sit in the body's centred column.
    let maxLineWidth: CGFloat?
    /// The text font's bold, so the title matches the headings below it.
    let font: NSFont
    /// Reading mode: the title is plain text, not a field, so it can't be renamed by accident.
    let isReadOnly: Bool
    /// Rename a note — the one the title was typed for, which may no longer be the one shown.
    let rename: (URL, String) -> Void
    let enterBody: () -> Void
    /// The title was clicked into: its pane becomes the active one, as with a
    /// click in the body (and Return then drops into this pane's body).
    let onFocus: () -> Void
    /// Incremented to put the caret in the title (↑ from the body's first line);
    /// only the active pane's title answers.
    let focusRequest: Int
    let takesFocusRequests: Bool
    @State private var draft: TitleDraft
    @FocusState private var focused: Bool
    /// Focus asked for from the keyboard: the caret goes to the title's end,
    /// where a focused field would otherwise select the whole name.
    @State private var caretToEnd = false

    init(fileURL: URL, maxLineWidth: CGFloat?, font: NSFont, isReadOnly: Bool,
         rename: @escaping (URL, String) -> Void, enterBody: @escaping () -> Void,
         onFocus: @escaping () -> Void, focusRequest: Int, takesFocusRequests: Bool) {
        self.focusRequest = focusRequest
        self.takesFocusRequests = takesFocusRequests
        self.fileURL = fileURL
        self.maxLineWidth = maxLineWidth
        self.font = font
        self.isReadOnly = isReadOnly
        self.rename = rename
        self.enterBody = enterBody
        self.onFocus = onFocus
        _draft = State(initialValue: TitleDraft(url: fileURL))
    }

    var body: some View {
        // Same font and padding in both branches, so the page doesn't shift when the mode flips.
        Group {
            if isReadOnly {
                Text(fileURL.deletingPathExtension().lastPathComponent)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Untitled", text: $draft.text)
                    .textFieldStyle(.plain)
                    .lineLimit(1)
                    .focused($focused)
                    .onChange(of: focused) { _, isFocused in
                        if isFocused { onFocus(); if caretToEnd { moveCaretToEnd() } } else { commit() }
                        caretToEnd = false
                    }
                    .onChange(of: focusRequest) { _, _ in
                        guard takesFocusRequests, !focused else { return }
                        caretToEnd = true
                        focused = true
                    }
                    // Enter and ↓ drop into the editor body. Space must NOT: titles have spaces
                    // in them, and stealing the first one made multi-word titles unwritable.
                    .onKeyPress(.return) { commit(); enterBody(); return .handled }
                    .onKeyPress(.downArrow) {
                        // An input method's candidate list keeps its arrows.
                        guard !isComposing else { return .ignored }
                        commit(); enterBody(); return .handled
                    }
            }
        }
        // Switched notes, or into reading mode, with an edit not yet committed: it
        // still renames the note it was typed for (#20), not the one shown now.
        .onChange(of: fileURL) { _, url in apply(draft.show(url)) }
        .onChange(of: isReadOnly) { _, readOnly in if readOnly { commit() } }
        .font(Font(font as CTFont))
        .frame(maxWidth: maxLineWidth ?? .infinity, alignment: .leading)
        .frame(maxWidth: .infinity)
        .foregroundStyle(Color(nsColor: EditorPalette.ink))
        .padding(.horizontal, EditorPalette.margin)
        .padding(.top, 22)
        .padding(.bottom, 6)
        .background(Color(nsColor: EditorPalette.paper))   // match the editor body
    }

    /// The field editor the focused title types into.
    private var fieldEditor: NSTextView? {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }
    private var isComposing: Bool { fieldEditor?.hasMarkedText() ?? false }

    /// After the field has taken focus (and selected its text, as fields do).
    private func moveCaretToEnd() {
        DispatchQueue.main.async {
            guard let editor = fieldEditor else { return }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    /// Rename for the edit, if it asks for one. The draft goes back to the note's
    /// current name either way: a rename that worked shows the new name once the
    /// note's URL follows, and one that didn't leaves the real name, not the typo.
    private func commit() {
        let pending = draft.rename
        draft.revert()
        apply(pending)
    }

    private func apply(_ pending: TitleDraft.Rename?) {
        if let pending { rename(pending.url, pending.name) }
    }
}

/// Enter confirms a single creation. Escape never creates an Untitled file.
private struct CreateItemSheet: View {
    let request: UIState.Creation
    let create: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.directory ? "New folder" : "New note").font(.headline)
            TextField("Untitled", text: $name).focused($focused)
                .onAppear { focused = true }
            HStack {
                if let folder = request.folder {
                    Label(folder.lastPathComponent, systemImage: "folder").lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create(name) }.keyboardShortcut(.defaultAction)
                    .disabled(name.contains("/") || name.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("."))
            }
        }.padding(22).frame(width: 360)
    }
}
