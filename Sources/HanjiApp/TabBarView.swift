import SwiftUI
import EditorEngine
import AppCore

private enum TabDrop: Transferable {
    case file(URL)
    case tab(UUID)

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in TabDrop.file(url) })
        ProxyRepresentation(importing: { (value: String) in
            guard let id = UUID(uuidString: value) else { throw CocoaError(.fileReadCorruptFile) }
            return TabDrop.tab(id)
        })
    }
}

/// Horizontal strip of one pane's open-note tabs. Tabs can be dragged to
/// reorder within the pane (insert-style); a trailing zone drops to the end.
/// When they don't all fit, the strip scrolls sideways, by a sideways swipe or
/// by an ordinary up-and-down wheel turn.
struct TabBarView: View {
    @EnvironmentObject var appState: AppState
    let pane: Pane
    @State private var dropTarget: UUID?
    @State private var endTargeted = false

    private func accept(_ items: [TabDrop], before target: UUID?) -> Bool {
        if case .tab(let id) = items.first {
            guard pane.tabs.contains(where: { $0.id == id }) else { return false }
            appState.moveTab(id, before: target, in: pane)
            return true
        }
        return appState.dropNotes(items.compactMap {
            if case .file(let url) = $0 { return url }
            return nil
        }, before: target, in: pane)
    }

    var body: some View {
        if !pane.tabs.isEmpty {
            SidewaysScroll {
                HStack(spacing: 0) {
                    ForEach(pane.tabs) { tab in
                        tabItem(tab)
                        if tab.id != pane.tabs.last?.id { Divider().frame(height: 16) }
                    }
                    // ⌘T's empty page shows as a tab of its own until a note opens.
                    if pane.activeTabID == nil {
                        Divider().frame(height: 16)
                        emptyTabItem
                    }
                    // Trailing drop zone → move to the end.
                    Color.clear
                        .frame(width: 40, height: 32)
                        .overlay(alignment: .leading) {
                            if endTargeted { Rectangle().fill(Color.accentColor).frame(width: 2) }
                        }
                        .dropDestination(for: TabDrop.self) { items, _ in
                            endTargeted = false
                            return accept(items, before: nil)
                        } isTargeted: { endTargeted = $0 }
                }
            }
            .frame(height: 32)
            .background(Color(nsColor: EditorPalette.sidebar))
            .background(TabDragAnchor(.strip(pane, appState)))
            .dropDestination(for: TabDrop.self) { items, _ in
                accept(items, before: nil)
            }
            Divider()
        }
    }

    /// The empty "New tab" (⌘T): no note yet. Closing it goes back to the last tab.
    private var emptyTabItem: some View {
        let isActive = pane.id == appState.activePaneID
        return HStack(spacing: 6) {
            Text("New tab")
                .font(.callout).lineLimit(1)
                .foregroundStyle(isActive ? .primary : .secondary)
            Button { appState.focusPane(pane.id); appState.closeEmptyTab() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(isActive ? Color(nsColor: EditorPalette.paper) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { appState.focusPane(pane.id) }
    }

    private func tabItem(_ tab: OpenTab) -> some View {
        let isActive = pane.id == appState.activePaneID && tab.id == pane.activeTabID
        let dirty = isActive ? appState.isDirty : tab.isDirty
        return HStack(spacing: 6) {
            if tab.isReading {
                Image(systemName: "book").font(.system(size: 10)).foregroundStyle(.secondary)
                    .accessibilityLabel("Reading mode")
                    .help("Reading mode (⌘E)")
            }
            Text(tab.file.url.deletingPathExtension().lastPathComponent)
                .font(.callout).lineLimit(1)
                .foregroundStyle(isActive ? .primary : .secondary)
                .overlay {
                    TabDragAnchor(.title(tab.id) { appState.focusPane(pane.id); appState.switchTab(tab.id) })
                }
            if dirty { Circle().fill(Color.secondary).frame(width: 6, height: 6) }
            if tab.isPinned {
                // Pinned: no close button — unpin first (click the pin, or the menu).
                Button { appState.togglePin(tab.id) } label: {
                    Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Unpin")
            } else {
                Button { appState.focusPane(pane.id); appState.closeTab(tab.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).frame(height: 32)
        .background(isActive ? Color(nsColor: EditorPalette.paper) : Color.clear)
        .overlay(alignment: .leading) {
            if dropTarget == tab.id {
                Rectangle().fill(Color.accentColor).frame(width: 2)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { appState.focusPane(pane.id); appState.switchTab(tab.id) }
        .contextMenu {
            // A pinned tab doesn't close until it's unpinned, as with ⌘W.
            Button("Close") { appState.focusPane(pane.id); appState.closeTab(tab.id) }
                .disabled(tab.isPinned)
            Divider()
            Button(tab.isPinned ? "Unpin" : "Pin") { appState.togglePin(tab.id) }
            Divider()
            Button("Move to Left Pane") { appState.moveTabToSide(tab.id, .left) }
                .disabled(!appState.canMoveTab(tab.id, .left))
            Button("Move to Right Pane") { appState.moveTabToSide(tab.id, .right) }
                .disabled(!appState.canMoveTab(tab.id, .right))
        }
        .background(TabDragAnchor(.tab(tab.id)))
        .draggable(tab.id.uuidString)
        .dropDestination(for: TabDrop.self) { items, _ in
            return accept(items, before: tab.id)
        } isTargeted: { hovering in
            if hovering { dropTarget = tab.id }
            else if dropTarget == tab.id { dropTarget = nil }
        }
    }
}
