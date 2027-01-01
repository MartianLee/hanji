import SwiftUI
import AppCore

/// The list and horizontal strip live in separate hosting views. Use window
/// coordinates for quick drops that finish before an AppKit drag session starts.
struct TabDragAnchor: NSViewRepresentable {
    enum Role {
        case file(URL, () -> Void)
        case title(UUID, () -> Void)
        case tab(UUID)
        case strip(Pane, AppState)
    }
    let role: Role
    init(_ role: Role) { self.role = role }

    func makeNSView(context: Context) -> Marker { Marker(frame: .zero) }
    func updateNSView(_ view: Marker, context: Context) { view.role = role }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Marker, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Marker: NSView, NSDraggingSource {
        private static let markers = NSHashTable<Marker>.weakObjects()
        var role: Role?
        private var press: NSEvent?
        private var dragStart: TimeInterval?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Self.markers.remove(self)
            if window != nil { Self.markers.add(self) }
            press = nil
        }

        // Leave modified selections, context menus and close buttons to SwiftUI.
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch role {
            case .file, .title: break
            default: return nil
            }
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  event.modifierFlags.intersection([.command, .shift, .control]).isEmpty else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            press = event
            dragStart = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = press?.locationInWindow else { return }
            let point = event.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 4 else { return }
            // Give a quick release one frame to arrive. Sustained drags
            // use AppKit for previews, cancellation and folder/Finder drops.
            guard let dragStart else { dragStart = event.timestamp; return }
            guard event.timestamp - dragStart >= 0.016 else { return }
            let item: NSDraggingItem
            switch role {
            case .file(let url, _): item = NSDraggingItem(pasteboardWriter: url as NSURL)
            case .title(let id, _): item = NSDraggingItem(pasteboardWriter: id.uuidString as NSString)
            default: return
            }
            press = nil
            let icon = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
            item.setDraggingFrame(NSRect(origin: convert(point, from: nil), size: NSSize(width: 24, height: 24)), contents: icon)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            if context == .withinApplication { return [.copy, .move] }
            if case .file = role { return .copy }
            return []
        }

        private func contains(_ point: NSPoint) -> Bool {
            let local = convert(point, from: nil)
            return bounds.contains(local) && visibleRect.contains(local) && !isHiddenOrHasHiddenAncestor
        }

        override func mouseUp(with event: NSEvent) {
            guard press != nil else { return }
            press = nil
            let point = event.locationInWindow
            if dragStart == nil {
                guard contains(point) else { return }
                switch role {
                case .file(_, let select), .title(_, let select): select()
                default: break
                }
                return
            }
            let hits = Self.markers.allObjects.filter { $0.window === window && $0.contains(point) }
            for hit in hits {
                guard case let .strip(pane, state) = hit.role, !state.relocating else { continue }
                let before = hits.compactMap { marker -> UUID? in
                    if case .tab(let id) = marker.role { return id }
                    return nil
                }.first
                switch role {
                case .file(let url, _): state.dropNotes([url], before: before, in: pane)
                case .title(let id, _): state.moveTab(id, before: before, in: pane)
                default: break
                }
                return
            }
        }
    }
}
