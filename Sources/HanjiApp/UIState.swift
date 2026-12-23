import SwiftUI

enum PaletteMode { case commands, files, moveTo }

enum SidebarMode { case files, search }

@MainActor
final class UIState: ObservableObject {
    @Published var palette: PaletteMode?
    /// The history window, over the main one.
    @Published var history: HistoryScope?
    /// Expanded sidebar folders (lives here so menu commands can collapse/expand all).
    @Published var expandedFolders: Set<URL> = []
    /// Ask the sidebar to start an inline rename for a just-created item (set by
    /// context menus and the ⌘N/⇧⌘N menu commands alike).
    @Published var renameRequest: URL?
    @Published var sidebarMode: SidebarMode = .files
    /// Incremented to ask the search panel to grab keyboard focus (⇧⌘F).
    @Published var searchFocusToken = 0
    /// Incremented to ask the active pane's title to take the keyboard (↑ from
    /// the first line of the note's body).
    @Published var titleFocusToken = 0
    /// A query for the search panel to run (clicking a `#tag` sets "#tag"); the
    /// panel takes it and clears it.
    @Published var searchRequest: String?

    /// Show the sidebar's search with `query` in it.
    func search(_ query: String) {
        sidebarMode = .search
        leftSidebarVisible = true
        replaceVisible = false                   // that looks for the text as it is
        searchRequest = query
    }
    /// Show the search panel, with the keyboard in its field. The sidebar may
    /// have been hidden (⌘B).
    func showSearch() {
        sidebarMode = .search
        leftSidebarVisible = true
        searchFocusToken += 1
    }
    /// Whether the search panel shows its replace row (⌥⇧⌘F, or the toggle).
    @Published var replaceVisible = false
    /// Left sidebar (files / search) visibility (⌘B); persisted, open by default.
    @Published var leftSidebarVisible: Bool = UserDefaults.standard.object(forKey: "io.hanji.leftSidebar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(leftSidebarVisible, forKey: "io.hanji.leftSidebar") }
    }
    /// Right plugin sidebar (Backlinks/Calendar) visibility; persisted, closed by default.
    @Published var rightSidebarVisible: Bool = UserDefaults.standard.object(forKey: "io.hanji.rightSidebar") as? Bool ?? false {
        didSet { UserDefaults.standard.set(rightSidebarVisible, forKey: "io.hanji.rightSidebar") }
    }
}
