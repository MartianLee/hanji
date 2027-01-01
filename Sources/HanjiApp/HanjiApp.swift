import SwiftUI
import AppKit
import AppCore
import ExtensionSDK
import PluginCatalog
import CoreRenderers
import VaultKit
import MKSearchKit

/// Saves every note before ⌘Q — the scene-phase flush alone doesn't wait for an
/// autosave still in flight, and can't stop the quit when a save fails.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    /// Opens a main window — SwiftUI's `openWindow`, handed over by the window's
    /// content (`MainWindowOpener`), since the delegate has no environment.
    var openMainWindow: (() -> Void)?
    static let mainWindowID = "main"
    /// Goes where a `hanji://` address points; set once the vault is open.
    var follow: ((URL) -> Void)? { didSet { openWaiting() } }
    private var waiting: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        waiting += urls
        openWaiting()
    }

    private func openWaiting() {
        guard let follow else { return }                 // launched by the address
        let urls = waiting
        waiting = []
        guard !urls.isEmpty else { return }
        showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
        urls.forEach(follow)
    }

    /// The Dock icon clicked with the window closed brings a window back. SwiftUI
    /// does that on its own only for an app it takes to be built with a current
    /// SDK: SwiftPM stamps this binary with its deployment target (macOS 14) as
    /// the SDK too, and in that compatibility mode the reopen did nothing — the
    /// app kept running, windowless, until quit. A minimized window comes back
    /// instead of a second one. (Once the stamp is right, SwiftUI's own window
    /// is open by the time this runs, and this does nothing.)
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DispatchQueue.main.async { [weak self] in self?.showMainWindow() }
        return true
    }

    private func showMainWindow() {
        let main = NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix(Self.mainWindowID) == true }
        if main.contains(where: \.isVisible) { return }
        if let minimized = main.first(where: \.isMiniaturized) { minimized.deminiaturize(nil); return }
        openMainWindow?()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else { return .terminateNow }
        guard !appState.relocating && !appState.creatingItem else { return .terminateCancel }
        let unsaved = appState.saveAllForClose()
        guard !unsaved.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = unsaved.count == 1
            ? "\u{201C}\(unsaved[0])\u{201D} has changes that couldn\u{2019}t be saved."
            : "\(unsaved.count) notes have changes that couldn\u{2019}t be saved."
        alert.informativeText = "The note changed on disk, or Hanji couldn\u{2019}t write it. If you quit now, those edits are lost."
        alert.addButton(withTitle: "Cancel")
        let quit = alert.addButton(withTitle: "Quit Anyway")
        quit.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

/// Hands SwiftUI's `openWindow` to the app delegate, for the Dock's reopen.
private struct MainWindowOpener: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Color.clear.onAppear { delegate.openMainWindow = { openWindow(id: AppDelegate.mainWindowID) } }
    }
}

@main
struct HanjiApp: App {
    /// Settings ▸ Appearance ▸ Theme, for the whole app (nil follows the system).
    static func apply(_ theme: AppearanceTheme) {
        NSApp.appearance = theme.appearanceName.flatMap(NSAppearance.init(named:))
    }

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState(defaults: Self.preferences, historyFolder: Self.historyFolder)
    private static var preferences: UserDefaults {
        guard ProcessInfo.processInfo.environment["HANJI_OPEN_VAULT"] != nil,
              let isolated = UserDefaults(suiteName: "io.hanji.probe." + UUID().uuidString) else { return .standard }
        return isolated
    }
    /// Test vaults leave no versions among the user's.
    private static var historyFolder: URL? {
        let environment = ProcessInfo.processInfo.environment
        return environment["HANJI_OPEN_VAULT"] == nil ? NoteHistory.defaultFolder
            : environment["HANJI_HISTORY"].map { URL(fileURLWithPath: $0) }
    }
    @StateObject private var pluginManager = PluginManager()
    @StateObject private var uiState = UIState()
    @State private var activated = false
    // Retained for the app's lifetime: plugin command closures capture the host weakly,
    // so without a strong reference here the Host would deallocate after activation and
    // every command would become a silent no-op.
    @State private var host: AppCore.Host?
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup(id: AppDelegate.mainWindowID) {
            ContentView()
                .background(MainWindowOpener(delegate: appDelegate))
                .environmentObject(appState)
                .environmentObject(pluginManager)
                .environmentObject(uiState)
                .frame(minWidth: 900, minHeight: 560)
                .disabled(appState.relocating)
                .overlay {
                    if appState.relocating {
                        ProgressView("Updating files and links…")
                            .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { appState.flushPendingSave() }
                }
                .onChange(of: appState.theme) { _, theme in Self.apply(theme) }
                .onAppear {
                    // Direct launches can bypass Launch Services, including an older installed copy.
                    let probe = ProcessInfo.processInfo.environment["HANJI_OPEN_VAULT"] != nil
                    if !activated, !probe, let id = Bundle.main.bundleIdentifier,
                       let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                        .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                            ($0.launchDate ?? .distantPast) < (NSRunningApplication.current.launchDate ?? .distantFuture) }) {
                        other.activate()
                        NSApp.terminate(nil)
                        return
                    }
                    appDelegate.appState = appState
                    Self.apply(appState.theme)
                    NSApp.setActivationPolicy(.regular)
                    if !probe { NSApp.activate(ignoringOtherApps: true) }
                    guard !activated else { return }
                    activated = true
                    // A mouse's back/forward buttons step through the tab's history,
                    // as in Obsidian and browsers.
                    _ = NSEvent.addLocalMonitorForEvents(matching: .otherMouseDown) { [weak appState] event in
                        switch event.buttonNumber {
                        case 3: appState?.goBack(); return nil
                        case 4: appState?.goForward(); return nil
                        default: return event
                        }
                    }
                    let h = Host(appState: appState, pluginManager: pluginManager)
                    host = h   // retain for the app's lifetime
                    h.renderers.register(CardRenderer())
                    h.renderers.register(MermaidRenderer())
                    h.renderers.register(MathRenderer())
                    h.renderers.register(DataviewRenderer(query: { [weak appState] parsed in
                        (try? appState?.searchIndex?.dataview(parsed)) ?? []
                    }))
                    // First-party shell command: keyboard-driven move via the folder palette.
                    h.commands.register(Command(id: "tab.togglePin", title: "Pin or unpin this tab",
                                                isAvailable: { [weak appState] in appState?.activeTabID != nil }) { [weak appState] in
                        if let id = appState?.activeTabID { appState?.togglePin(id) }
                    })
                    h.commands.register(Command(id: "tab.toggleReading", title: "Toggle reading mode",
                                                isAvailable: { [weak appState] in appState?.activeTabID != nil }) { [weak appState] in
                        if let id = appState?.activeTabID { appState?.toggleReading(id) }
                    })
                    h.commands.register(Command(id: "file.moveTo", title: "Move note to folder\u{2026}") { [weak uiState, weak appState] in
                        guard appState?.selectedFile != nil else { return }
                        uiState?.palette = .moveTo
                    })

                    h.commands.register(Command(id: "history.note", title: "Version history\u{2026}",
                                                isAvailable: { [weak appState] in appState?.selectedFile != nil }) { [weak uiState, weak appState] in
                        if let appState, let file = appState.selectedFile { uiState?.history = .note(appState.relativePath(of: file.url)) }
                    })
                    h.commands.register(Command(id: "history.others", title: "Changes by other apps\u{2026}") { [weak uiState] in
                        uiState?.history = .others
                    })

                    // Reserve built-in IDs before enabling third-party contributions.
                    pluginManager.activate(PluginCatalog.makePlugins(), host: h)

                    // Test/E2E hook: open the sidebar in search mode (screenshot runs).
                    if ProcessInfo.processInfo.environment["HANJI_SIDEBAR"] == "search" {
                        uiState.sidebarMode = .search
                    }
                    if let vaultPath = ProcessInfo.processInfo.environment["HANJI_OPEN_VAULT"] {
                        let url = URL(fileURLWithPath: (vaultPath as NSString).expandingTildeInPath)
                        appState.openVault(at: url, restoringWorkspace: false)   // probes start from a known state
                        if let first = appState.files.first { appState.open(first) }
                    } else if let recent = appState.recentVaults.first,
                              FileManager.default.fileExists(atPath: recent.path) {
                        appState.openVault(at: recent)   // reopen last vault, with the tabs it had open
                    }
                    appDelegate.follow = { [weak appState, weak uiState] url in
                        guard let appState, let uiState, let link = appState.follow(address: url) else { return }
                        uiState.palette = nil
                        uiState.history = nil
                        switch link.action {
                        case .open: break
                        case .search(let query): uiState.search(query)
                        case .changes: uiState.history = .others
                        }
                    }
                }
        }
        // An address goes to the window there is (AppDelegate.application(_:open:));
        // left to SwiftUI, each one opened another.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") { newNoteInTab() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(appState.creatingItem || appState.relocating || appState.vaultRoot == nil)
                Button("New Tab") { appState.newEmptyTab() }   // ⌘T: an empty page, as in Obsidian
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Folder") {
                    uiState.creation = .init(folder: nil, directory: true)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(appState.creatingItem || appState.relocating || appState.vaultRoot == nil)
            }
            CommandGroup(after: .undoRedo) {
                Button("Undo File Operation") { appState.undoLastFileOperation() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(!appState.canUndoFileOperation)
            }
            CommandGroup(after: .saveItem) {
                Button("Save") { appState.save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!appState.isDirty)
                Button("Version History\u{2026}") {
                    if let file = appState.selectedFile { uiState.history = .note(appState.relativePath(of: file.url)) }
                }
                .disabled(appState.selectedFile == nil)
                Button("Changes by Other Apps\u{2026}") { uiState.history = .others }
                    .disabled(appState.vaultRoot == nil)
                Button("Close Tab") {
                    if let id = appState.activeTabID { appState.closeTab(id) } else { appState.closeEmptyTab() }
                }
                .keyboardShortcut("w", modifiers: .command)
                Button(appState.tabs.first { $0.id == appState.activeTabID }?.isPinned == true ? "Unpin Tab" : "Pin Tab") {
                    if let id = appState.activeTabID { appState.togglePin(id) }
                }
                .disabled(appState.activeTabID == nil)
                Button("Split Right") { appState.splitRight() }
                    .keyboardShortcut("\\", modifiers: .command)
                Button("Move Tab Right") {
                    if let id = appState.activeTabID { appState.moveTabToSide(id, .right) }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])   // ⌃⌘ can belong to Spaces (#8)
                Button("Move Tab Left") {
                    if let id = appState.activeTabID { appState.moveTabToSide(id, .left) }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .shift])
            }
            CommandGroup(after: .textEditing) {
                // Routed to whatever NSTextView is first responder; AppKit reads the
                // action off the sender's tag, so each item carries its own.
                Button("Find…") { Self.findAction(.showFindInterface) }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Find Next") { Self.findAction(.nextMatch) }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") { Self.findAction(.previousMatch) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button("Replace…") { Self.findAction(.showReplaceInterface) }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Divider()
                Button("Find and Replace in Vault…") {
                    uiState.replaceVisible = true
                    uiState.showSearch()
                }
                .keyboardShortcut("f", modifiers: [.command, .option, .shift])
            }
            CommandGroup(after: .sidebar) {
                Toggle("Reading Mode", isOn: Binding(
                    get: { appState.isActiveTabReading },
                    set: { _ in if let id = appState.activeTabID { appState.toggleReading(id) } }))
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(appState.activeTabID == nil)
                Divider()
                Button(uiState.leftSidebarVisible ? "Hide File Sidebar" : "Show File Sidebar") {
                    uiState.leftSidebarVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: .command)
                Button("Toggle Right Sidebar") { uiState.rightSidebarVisible.toggle() }
                    .keyboardShortcut("b", modifiers: [.command, .option])
                Button("Collapse All Folders") { uiState.expandedFolders = [] }
                Button("Expand All Folders") { uiState.expandedFolders = Self.allFolders(in: appState.tree) }
            }
            CommandMenu("Go") {
                Button("Back") { appState.goBack() }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(!appState.canGoBack)
                Button("Forward") { appState.goForward() }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(!appState.canGoForward)
                Divider()
                Button("Command Palette") { uiState.palette = .commands }
                    .keyboardShortcut("p", modifiers: .command)
                Button("Quick Switcher") { uiState.palette = .files }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Search in Vault") { uiState.showSearch() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }
        Settings {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(pluginManager)
        }
    }

    /// Ask for a name before touching the vault.
    private func newNoteInTab() {
        uiState.creation = .init(folder: nil, directory: false)
    }

    /// Drive AppKit's find bar on whichever text view is first responder.
    /// `performTextFinderAction(_:)` reads the requested action off the sender's
    /// `tag`, so we hand it a menu item carrying that tag.
    private static func findAction(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSTextView.performTextFinderAction(_:)), to: nil, from: item)
    }

    private static func allFolders(in nodes: [FileNode]) -> Set<URL> {
        var out = Set<URL>()
        func walk(_ nodes: [FileNode]) {
            for node in nodes where node.isDirectory {
                out.insert(node.url)
                walk(node.children ?? [])
            }
        }
        walk(nodes)
        return out
    }
}
