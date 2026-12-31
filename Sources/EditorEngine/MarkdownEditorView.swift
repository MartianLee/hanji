import SwiftUI
import AppKit
import MarkdownCore
import ExtensionSDK

/// NSTextView that lets a callback handle a click (used for task checkboxes).
final class ClickableTextView: NSTextView {
    /// Readable line length: keep the text in a centred column this wide (nil:
    /// full width). The side insets follow the view's width.
    var maxLineWidth: CGFloat? { didSet { if oldValue != maxLineWidth { updateColumn() } } }
    /// Called when the column moves (resize, width change): overlays follow it.
    var onColumnChange: (() -> Void)?
    static let sideInset = EditorPalette.margin

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = bounds.width
        let oldInset = textContainerInset.width
        super.setFrameSize(newSize)
        updateColumn()
        if oldWidth != bounds.width && oldInset == textContainerInset.width { onColumnChange?() }
    }

    private func updateColumn() {
        let side = maxLineWidth.map { max(Self.sideInset, (bounds.width - $0) / 2) } ?? Self.sideInset
        guard abs(textContainerInset.width - side) > 0.5 else { return }
        textContainerInset = NSSize(width: side, height: textContainerInset.height)
        onColumnChange?()
    }

    /// Bands to colour behind the text: lines another app changed.
    var markBands: ((NSRect) -> [NSRect])?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let bands = markBands?(rect) ?? []
        guard !bands.isEmpty else { return }
        NSColor.systemGreen.withAlphaComponent(0.16).setFill()
        bands.forEach { $0.fill(using: .sourceOver) }
        // The edge says it without the colour.
        NSColor.systemGreen.setFill()
        bands.forEach { NSRect(x: $0.minX, y: $0.minY, width: 3, height: $0.height).fill() }
    }

    var onClick: ((Int) -> Bool)?
    var onBecameFirstResponder: (() -> Void)?
    var onResignedFirstResponder: (() -> Void)?
    /// Offered each key command (↑, Return, Esc, …) first; true means it was
    /// handled — the `[[` suggestion list uses it while it's open.
    var onCommand: ((Selector) -> Bool)?

    override func doCommand(by selector: Selector) {
        if onCommand?(selector) == true { return }
        super.doCommand(by: selector)
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onResignedFirstResponder?() }
        return ok
    }
    /// Whether an offset sits inside a fenced code block, answered by the coordinator
    /// (which keeps the regions fresh). Inside a fence a line like `- name: foo` is
    /// code, not a list, so Return and Tab must behave as they do in any editor.
    var isInsideCodeBlock: ((Int) -> Bool)?
    /// The pointer resting on text: the character under it (nil when it left
    /// the view) and the modifier keys held — for link previews.
    var onHover: ((Int?, NSEvent.ModifierFlags) -> Void)?
    /// Whether a click at an offset does something (a link, a tag, a footnote
    /// mark) — the pointer becomes a hand there.
    var isClickable: ((Int) -> Bool)?
    private var hoverArea: NSTrackingArea?
    private var hoverPoint: NSPoint?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        hoverPoint = p
        let offset = characterIndexForInsertion(at: p)
        onHover?(offset, event.modifierFlags)
        // After super, which puts the I-beam back on every move.
        if isClickable?(offset) == true { NSCursor.pointingHand.set() }
    }
    override func cursorUpdate(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isClickable?(characterIndexForInsertion(at: p)) == true { NSCursor.pointingHand.set() }
        else { super.cursorUpdate(with: event) }
    }
    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        // ⌘ pressed while already resting on a link counts.
        if let hoverPoint { onHover?(characterIndexForInsertion(at: hoverPoint), event.modifierFlags) }
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoverPoint = nil
        onHover?(nil, [])
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let idx = characterIndexForInsertion(at: p)
        if onClick?(idx) == true { return }
        super.mouseDown(with: event)
    }
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onBecameFirstResponder?() }
        return ok
    }

    /// A markdown table pasted as text gets lines of its own (`TablePaste`), so
    /// it's drawn as a grid at once with the caret below it.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        // Plain text arrives under its legacy name (NSStringPboardType) as often as the modern one.
        guard type == .string || type.rawValue == "NSStringPboardType",
              let text = pboard.string(forType: .string), text.contains("|") else {
            return super.readSelection(from: pboard, type: type)
        }
        let sel = selectedRange()
        let ns = string as NSString
        let atLineStart = sel.location == 0 || ns.character(at: sel.location - 1) == 0x0A
        let adjusted = TablePaste.adjusted(text, atLineStart: atLineStart)
        guard adjusted != text else { return super.readSelection(from: pboard, type: type) }
        insertText(adjusted, replacementRange: sel)
        return true
    }

    /// ↑ with the caret already on the note's first line: offered here before the
    /// usual move (to the line's start); true means it was taken — the caret
    /// leaves the body for the note's title.
    var onMoveUpAtTop: (() -> Bool)?

    override func moveUp(_ sender: Any?) {
        if selectedRange().length == 0, !hasMarkedText(), caretIsOnFirstLine, onMoveUpAtTop?() == true { return }
        super.moveUp(sender)
    }

    /// The caret is on the first line as drawn: a wrapped first paragraph's
    /// later lines don't count.
    private var caretIsOnFirstLine: Bool {
        let caret = selectedRange().location
        guard let tlm = textLayoutManager,
              let line = tlm.textLayoutFragment(for: tlm.documentRange.location)?.textLineFragments.first
        else { return caret == 0 }
        let end = NSMaxRange(line.characterRange)
        if caret < end { return true }
        // The end of a note that is one line, with no newline after it.
        let ns = string as NSString
        return caret == end && end == ns.length && (end == 0 || ns.character(at: end - 1) != 0x0A)
    }

    /// ⌘← on a list item stops where its text starts, past the bullet; pressed
    /// again it goes on to the start of the line — as in Obsidian. Only from the
    /// item's first line: on a wrapped item's later lines it's the usual move.
    override func moveToLeftEndOfLine(_ sender: Any?) {
        moveToItemText(extending: false) { super.moveToLeftEndOfLine(sender) }
    }
    override func moveToBeginningOfLine(_ sender: Any?) {
        moveToItemText(extending: false) { super.moveToBeginningOfLine(sender) }
    }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        moveToItemText(extending: true) { super.moveToLeftEndOfLineAndModifySelection(sender) }
    }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) {
        moveToItemText(extending: true) { super.moveToBeginningOfLineAndModifySelection(sender) }
    }

    /// Make the usual move, then — when it reached the start of a list item's
    /// line from somewhere past its bullet — stop at the item's text instead.
    private func moveToItemText(extending: Bool, _ move: () -> Void) {
        let before = selectedRange()
        move()
        let after = selectedRange()
        let ns = string as NSString
        let line = ns.lineRange(for: NSRange(location: after.location, length: 0))
        guard after.location == line.location, isInsideCodeBlock?(line.location) != true else { return }
        var end = NSMaxRange(line)
        while end > line.location, ns.character(at: end - 1) == 0x0A || ns.character(at: end - 1) == 0x0D { end -= 1 }
        guard let start = ListContinuation.contentStart(of: ns.substring(with: NSRange(location: line.location, length: end - line.location)))
        else { return }
        let text = line.location + start
        // Where the moving end was: past the bullet, on this line.
        guard before.location > text, before.location <= end else { return }
        setSelectedRange(extending ? NSRange(location: text, length: NSMaxRange(after) - text)
                                   : NSRange(location: text, length: 0))
    }

    /// Split at the caret. An empty nested item resumes its parent list.
    override func insertNewline(_ sender: Any?) {
        if let indent = codeIndent() {
            insertText("\n" + indent, replacementRange: selectedRange())
            return
        }
        guard let line = listLine(), let start = ListContinuation.contentStart(of: line.text),
              selectedRange().location >= line.range.location + start
        else { return super.insertNewline(sender) }
        switch ListContinuation.action(for: line.text) {
        case .none:
            super.insertNewline(sender)
        case .continue(let marker):
            insertText("\n" + marker, replacementRange: selectedRange())
            renumberList()
        case .end(let markerLength):
            if ListIndent.outdent(for: line.text) != nil { return insertBacktab(sender) }
            insertText("", replacementRange: NSRange(location: line.range.location, length: markerLength))
        }
    }

    /// Inside a code block, Return keeps the line's indentation, as a code editor
    /// does — a block nested in a list item has the fence's indent on every
    /// line, and typing it again on each one was the chore. The indent is the
    /// line's leading spaces and tabs up to the caret; nil (a plain newline)
    /// outside code or on a line without one.
    private func codeIndent() -> String? {
        guard let storage = textStorage else { return nil }
        let caret = selectedRange().location
        guard isInsideCodeBlock?(caret) == true else { return nil }
        let ns = storage.string as NSString
        let start = ns.lineRange(for: NSRange(location: caret, length: 0)).location
        var end = start
        while end < caret, ns.character(at: end) == 0x20 || ns.character(at: end) == 0x09 { end += 1 }
        return end > start ? ns.substring(with: NSRange(location: start, length: end - start)) : nil
    }

    /// Tab nests the list item the caret is in one level deeper — including the
    /// empty item Return just made, which is where you reach for Tab. Outside a
    /// list it stays an ordinary Tab. The caret keeps its place in the text, so
    /// indenting from mid-word doesn't move you.
    override func insertTab(_ sender: Any?) {
        if shiftSelectedList(outdent: false) { return }
        guard let line = listLine(), let unit = ListIndent.indent(for: line.text) else {
            return super.insertTab(sender)
        }
        let caret = selectedRange().location
        insertText(unit, replacementRange: NSRange(location: line.range.location, length: 0))
        setSelectedRange(NSRange(location: caret + (unit as NSString).length, length: 0))
        renumberList(moved: line.range.location)
    }

    /// Shift-Tab pulls the item back out one level.
    override func insertBacktab(_ sender: Any?) {
        if shiftSelectedList(outdent: true) { return }
        guard let line = listLine() else { return super.insertBacktab(sender) }
        // Already outermost: swallow it. Handing Shift-Tab back to NSTextView would
        // move focus to the previous key view, i.e. out of the editor entirely —
        // a surprising exit from a key the user now presses to outdent.
        guard let drop = ListIndent.outdent(for: line.text) else { return }
        let caret = selectedRange().location
        insertText("", replacementRange: NSRange(location: line.range.location, length: drop))
        setSelectedRange(NSRange(location: max(line.range.location, caret - drop), length: 0))
        renumberList(moved: line.range.location)
    }

    /// Move selected list rows as a block. A selection ending at column zero
    /// excludes the next row. Keep whole rows selected for repeated Tab keys.
    private func shiftSelectedList(outdent: Bool) -> Bool {
        let selection = selectedRange()
        guard selection.length > 0, let storage = textStorage else { return false }
        let ns = storage.string as NSString
        let block = ns.lineRange(for: selection)
        var rows: [String] = []
        var offset = block.location
        var hasItem = false
        var allItems = true
        while offset < NSMaxRange(block) {
            let range = ns.lineRange(for: NSRange(location: offset, length: 0))
            let row = ns.substring(with: range)
            if isInsideCodeBlock?(offset) != true && ListIndent.isListItem(row) {
                hasItem = true
                if outdent {
                    guard let count = ListIndent.outdent(for: row) else { return true }
                    rows.append((row as NSString).substring(from: count))
                } else {
                    rows.append(ListIndent.unit + row)
                }
            } else {
                allItems = false
            }
            offset = NSMaxRange(range)
        }
        guard hasItem else { return false }
        // Never replace a mixed selection containing list content with a tab.
        guard allItems else { return true }
        let replacement = rows.joined()
        insertText(replacement, replacementRange: block)
        setSelectedRange(NSRange(location: block.location, length: replacement.utf16.count))
        renumberList(moved: block.location)
        return true
    }

    /// Make the ordered list around the caret count in order again after Return,
    /// Tab or Shift-Tab reshuffled it (`moved` is the line Tab/Shift-Tab moved).
    /// The new numbers go in as one replacement, joined to the key's own edit so
    /// a single undo takes back both.
    private func renumberList(moved: Int? = nil) {
        guard let storage = textStorage else { return }
        let selection = selectedRange()
        let edits = ListRenumber.edits(in: storage.string, around: selection.location, moved: moved,
                                       isCode: { [weak self] in self?.isInsideCodeBlock?($0) == true })
        guard let first = edits.first, let last = edits.last else { return }
        let span = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let replacement = NSMutableString(string: (storage.string as NSString).substring(with: span))
        var updated = selection
        for e in edits.reversed() {
            replacement.replaceCharacters(in: NSRange(location: e.range.location - span.location, length: e.range.length),
                                          with: e.number)
            let delta = e.number.utf16.count - e.range.length
            if NSMaxRange(e.range) <= selection.location { updated.location += delta }
            else if NSMaxRange(e.range) <= NSMaxRange(selection) { updated.length += delta }
        }
        guard shouldChangeText(in: span, replacementString: replacement as String) else { return }
        storage.replaceCharacters(in: span, with: replacement as String)
        didChangeText()
        setSelectedRange(updated)
    }

    /// The caret's line when it is a list item that list editing owns — nil inside a
    /// fenced code block, where `- ` and `1. ` are just code.
    private func listLine() -> (range: NSRange, text: String)? {
        guard let line = caretLine(), ListIndent.isListItem(line.text),
              isInsideCodeBlock?(line.range.location) != true else { return nil }
        return line
    }

    /// The caret's line: its range in the storage (trailing newline excluded) and
    /// its text. nil when something is selected rather than a plain caret sitting
    /// in the text — list editing keys then fall back to their default behaviour.
    private func caretLine() -> (range: NSRange, text: String)? {
        guard let storage = textStorage else { return nil }
        let sel = selectedRange()
        guard sel.length == 0 else { return nil }
        let ns = storage.string as NSString
        let para = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        var length = para.length
        while length > 0 {
            let c = ns.character(at: para.location + length - 1)
            guard c == 0x0A || c == 0x0D else { break }
            length -= 1
        }
        let range = NSRange(location: para.location, length: length)
        return (range, ns.substring(with: range))
    }
}

/// Layout fragment that paints a full-width background behind code-block
/// paragraphs, so a fenced block reads as one solid slab — leading between
/// lines, blank lines, and the (marker-hidden) ``` fence lines included.
final class CodeBlockFragment: NSTextLayoutFragment {
    /// First/last paragraph of the block → rounded top/bottom corners.
    var roundsTop = false
    var roundsBottom = false
    /// The slab's width: the whole code column (not just the glyph extent),
    /// read from the text container when drawing. A fragment can be created
    /// before the view has a width (a note's first layout) and is kept, not
    /// recreated, once it has one — a width fixed at creation stayed at 0 or
    /// below and the slab didn't show until the block was edited.
    var fillWidth: CGFloat {
        let live = textLayoutManager?.textContainer?.size.width ?? 0
        return live > 0 ? live : fallbackWidth
    }
    /// The delegate's estimate, for when the container can't tell yet.
    var fallbackWidth: CGFloat = 0
    /// Where the slab starts: 0 for a top-level block, the code's own indent
    /// for one nested in a list item (it sits under the item's text).
    @objc var slabInset: CGFloat = 0

    /// TextKit 2 clips fragment drawing to this rect, so expand it to the full
    /// code column — otherwise the slab is cut to each line's glyph width.
    override var renderingSurfaceBounds: CGRect {
        let base = super.renderingSurfaceBounds
        guard fillWidth > 0 else { return base }
        let originX = layoutFragmentFrame.origin.x
        return CGRect(x: -originX, y: 0, width: fillWidth, height: layoutFragmentFrame.height)
            .union(base)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        // Span the full container width: `point` is in container coordinates, so
        // container x=0 sits at local x = -point.x; the slab then runs the whole
        // code column (empty lines and line leading included, top/bottom rounded).
        let width = fillWidth > 0 ? fillWidth : renderingSurfaceBounds.width
        // Overdraw 1pt into the next line so adjacent bands overlap — fractional
        // line heights otherwise leave a hairline antialiased seam at the join.
        // The block's last line keeps its exact height (rounded bottom corner).
        let extra: CGFloat = roundsBottom ? 0 : 1
        let rect = CGRect(x: -point.x + slabInset, y: 0, width: max(0, width - slabInset),
                          height: layoutFragmentFrame.height + extra)
        let radius: CGFloat = 8
        let path = CGMutablePath()
        let tl: CGFloat = roundsTop ? radius : 0
        let tr: CGFloat = roundsTop ? radius : 0
        let bl: CGFloat = roundsBottom ? radius : 0
        let br: CGFloat = roundsBottom ? radius : 0
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        if tr > 0 { path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                                tangent2End: CGPoint(x: rect.maxX, y: rect.minY + tr), radius: tr) }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        if br > 0 { path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                                tangent2End: CGPoint(x: rect.maxX - br, y: rect.maxY), radius: br) }
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        if bl > 0 { path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                                tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bl), radius: bl) }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        if tl > 0 { path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                                tangent2End: CGPoint(x: rect.minX + tl, y: rect.minY), radius: tl) }
        path.closeSubpath()
        context.addPath(path)
        // Solid, appearance-aware code background: a dark slab so light text
        // reads in dark mode, a light slab so dark text reads in light mode.
        context.setFillColor(EditorPalette.code.cgColor)
        context.fillPath()
        context.restoreGState()
        super.draw(at: point, in: context)
    }
}

/// What a list/task line's marker should render as (the raw `-`/`[ ]` glyphs are
/// hidden but keep their width, so clicks/toggles still map to them).
enum MarkerKind: Equatable { case bullet; case task(Bool) }

/// Draws a bullet • or a checkbox over a list/task line's (hidden) marker.
final class MarkerFragment: NSTextLayoutFragment {
    var kind: MarkerKind = .bullet
    /// Character offset of the raw marker within the line — non-zero for a nested
    /// item, whose `- ` sits after the indent. The glyph is drawn there, so a
    /// nested bullet steps right with its text instead of hugging the margin.
    var markerCharIndex: Int = 0

    override func draw(at point: CGPoint, in context: CGContext) {
        super.draw(at: point, in: context)   // glyphs first (the marker glyphs are clear)
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        // Anchor the marker to the FIRST text line's box, not the whole rendering
        // surface. Right after Return splits this paragraph, the surface can
        // transiently span the empty line below, dropping `renderingSurfaceBounds.midY`
        // into the inter-line gap — the bullet/checkbox then appears to fall onto the
        // line below until the next relayout. The first line fragment's typographic
        // bounds stay on this line regardless of the surface height.
        let lineFragment = textLineFragments.first
        let b = lineFragment?.typographicBounds ?? renderingSurfaceBounds
        // Not b.midY: `lineHeightMultiple` makes the line box taller than the text
        // and hangs the extra leading *above* it, so the box centre sits well above
        // the glyphs and the marker reads as floating. Centre on the font metrics
        // measured from the first glyph's baseline instead — x-height for the dot
        // (it should sit in the middle of the lowercase text it labels), cap height
        // for the checkbox (it stands as tall as the letters).
        let font = LivePreviewStyler.baseFont
        let baseline = b.minY + (lineFragment?.glyphOrigin.y ?? b.height * 0.8)
        let x = b.minX + (lineFragment?.locationForCharacter(at: markerCharIndex).x ?? 0)
        switch kind {
        case .bullet:
            let r: CGFloat = 2.4
            let midY = baseline - font.xHeight / 2
            context.setFillColor(NSColor.secondaryLabelColor.cgColor)
            context.fillEllipse(in: CGRect(x: x + 3, y: midY - r, width: r * 2, height: r * 2))
        case .task(let done):
            let midY = baseline - font.capHeight / 2
            let side: CGFloat = 13
            let rect = CGRect(x: x + 1, y: midY - side / 2, width: side, height: side)
            let box = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            if done {
                context.setFillColor(EditorPalette.accent.cgColor)
                context.addPath(box); context.fillPath()
                context.setStrokeColor(NSColor.white.cgColor)
                context.setLineWidth(1.7); context.setLineCap(.round); context.setLineJoin(.round)
                context.move(to: CGPoint(x: rect.minX + 3, y: midY + 0.5))
                context.addLine(to: CGPoint(x: rect.minX + 5.4, y: midY + 3.2))
                context.addLine(to: CGPoint(x: rect.maxX - 2.8, y: midY - 3.2))
                context.strokePath()
            } else {
                context.setStrokeColor(NSColor.secondaryLabelColor.cgColor)
                context.setLineWidth(1.3)
                context.addPath(box); context.strokePath()
            }
        }
        context.restoreGState()
    }
}

/// Hosting view for inline widgets that is transparent to hit-testing, so clicks and
/// scroll fall through to the text view beneath: clicking a rendered block places the
/// caret in it (revealing the source, like arrow keys do) and scrolling over it scrolls
/// the editor instead of being swallowed by the widget (e.g. a mermaid WKWebView).
final class PassthroughHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Markdown editing surface (TextKit 2): incremental Live Preview (inline styling
/// + caret-aware marker hiding) + inline widget rendering for fenced code blocks
/// (via the registered renderers) and images. Widgets reserve the height they need
/// (measured via NSHostingView.fittingSize) and reveal raw source when edited.
public struct MarkdownEditorView: NSViewRepresentable {

    @Binding public var text: String
    /// What `text` belongs to: the same object for as long as it's the same note.
    /// One editor shows note after note, and undo is kept apart by this.
    public var note: AnyObject?
    /// Goes up when `text` was replaced by another version from disk. The editor
    /// makes that an edit of its own, so ⌘Z takes it back; text replaced in any
    /// other way starts the note's undo over.
    public var diskRevision: Int
    /// The note before another app changed it: what's different since is marked.
    public var beforeOthers: String?
    public var renderers: RendererRegistry?
    public var vaultRoot: URL?
    @Binding public var cursorOffset: Int?
    public var fontSize: CGFloat
    /// Body line height, as a multiple (Settings ▸ Appearance).
    public var lineHeight: CGFloat
    /// Readable line length: the text column's width, or nil for the full width.
    public var maxLineWidth: CGFloat?
    /// Text and code fonts, as `EditorFonts` choices ("" = the system's).
    public var textFont: String
    public var codeFont: String
    /// Notes a `[[` link can point at (vault-relative paths without `.md`),
    /// asked for when the suggestion list opens.
    public var linkTargets: (() -> [String])?
    /// Called when a wiki/markdown link is clicked, with the raw link target.
    public var onOpenLink: ((String) -> Void)?
    /// Called when a web or mail link (`WebLinks`) is clicked.
    public var onOpenURL: ((URL) -> Void)?
    /// Called when a `#tag` is clicked, with the tag's name (no `#`).
    public var onOpenTag: ((String) -> Void)?
    /// Called when the editor text view becomes first responder (user clicks or tabs into it).
    public var onFocus: (() -> Void)?
    /// Called with the caret's offset whenever it moves (live editor only), so
    /// navigation history can come back to it.
    public var onCaretMove: ((Int) -> Void)?
    /// Called for ↑ pressed with the caret on the note's first line (not in
    /// reading mode): the caret is leaving the body, upwards — for the title.
    /// Nil leaves ↑ as the usual move.
    public var onLeaveTop: (() -> Void)?
    /// False when `text` is a snapshot rather than the live buffer (an inactive
    /// split pane). Such an editor can't save an edit, so a click only focuses it.
    public var isLive: Bool
    /// Reading mode: no line shows its Markdown source, and only checkbox
    /// toggles change the note.
    public var isReading: Bool
    /// The `cursorOffset` jump puts its line at the top of the view (an outline
    /// click) instead of just bringing the caret into view.
    public var jumpsToTop: Bool
    /// The `cursorOffset` jump puts the wrapped line starting at this offset at
    /// the top of the view, scrolled `jumpTopDelta` points into it (a tab shown
    /// again where it was left), whatever the caret's line.
    public var jumpTopLine: Int?
    public var jumpTopDelta: CGFloat
    /// Called as the view scrolls (an inactive pane's editor too), at most once
    /// per runloop turn, with where it is: the offset where the wrapped line at
    /// the top starts — inside a paragraph, for a long one — and how many points
    /// past that line's top the view is. Handed back as `jumpTopLine` /
    /// `startTopLine` with its delta, it gives the very same view.
    public var onViewportTopChange: ((Int, CGFloat) -> Void)?
    /// Where the editor starts when it's made with no jump pending for it: the
    /// caret, and the top as reported. How an inactive pane — which jumps
    /// don't reach — comes back where its note was left. Applied once.
    public var startCaret: Int?
    public var startTopLine: Int?
    public var startTopDelta: CGFloat
    /// The note a link target names (title and text), for embeds and link
    /// previews; nil when there's no such note.
    public var notePreview: ((String) -> NotePreview?)?

    public init(text: Binding<String>, note: AnyObject? = nil,
                diskRevision: Int = 0, beforeOthers: String? = nil, renderers: RendererRegistry? = nil, vaultRoot: URL? = nil,
                cursorOffset: Binding<Int?> = .constant(nil), fontSize: CGFloat = 16,
                lineHeight: CGFloat = 1.6, maxLineWidth: CGFloat? = nil,
                textFont: String = "", codeFont: String = "",
                linkTargets: (() -> [String])? = nil,
                onOpenLink: ((String) -> Void)? = nil, onOpenURL: ((URL) -> Void)? = nil,
                onFocus: (() -> Void)? = nil, isLive: Bool = true,
                onOpenTag: ((String) -> Void)? = nil,
                onCaretMove: ((Int) -> Void)? = nil,
                isReading: Bool = false,
                jumpsToTop: Bool = false, jumpTopLine: Int? = nil, jumpTopDelta: CGFloat = 0,
                onViewportTopChange: ((Int, CGFloat) -> Void)? = nil,
                notePreview: ((String) -> NotePreview?)? = nil,
                startCaret: Int? = nil, startTopLine: Int? = nil, startTopDelta: CGFloat = 0,
                onLeaveTop: (() -> Void)? = nil) {
        self.onLeaveTop = onLeaveTop
        self.notePreview = notePreview
        self.jumpsToTop = jumpsToTop
        self.jumpTopLine = jumpTopLine
        self.jumpTopDelta = jumpTopDelta
        self.startCaret = startCaret
        self.startTopLine = startTopLine
        self.startTopDelta = startTopDelta
        self.onViewportTopChange = onViewportTopChange
        self.onOpenTag = onOpenTag
        self.onCaretMove = onCaretMove
        self.isLive = isLive
        self.isReading = isReading
        self._text = text
        self.note = note
        self.diskRevision = diskRevision
        self.beforeOthers = beforeOthers
        self.renderers = renderers
        self.vaultRoot = vaultRoot
        self._cursorOffset = cursorOffset
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.maxLineWidth = maxLineWidth
        self.textFont = textFont
        self.codeFont = codeFont
        self.linkTargets = linkTargets
        self.onOpenLink = onOpenLink
        self.onOpenURL = onOpenURL
        self.onFocus = onFocus
    }

    public func makeNSView(context: Context) -> NSScrollView {
        LivePreviewStyler.baseFontSize = fontSize
        LivePreviewStyler.lineHeightMultiple = lineHeight
        LivePreviewStyler.textFont = textFont
        LivePreviewStyler.codeFont = codeFont
        let textView = ClickableTextView(usingTextLayoutManager: true)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        // Markdown is plain text: `---` is a rule or frontmatter and `"` is a
        // quote, so the system's smart dashes/quotes (on by default) must not
        // rewrite what's typed.
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.font = LivePreviewStyler.baseFont
        textView.typingAttributes = LivePreviewStyler.typingAttributes
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: ClickableTextView.sideInset, height: 12)
        textView.maxLineWidth = maxLineWidth
        textView.onColumnChange = { [weak coordinator = context.coordinator] in coordinator?.columnDidMove() }
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        // In-note find/replace (⌘F). The find bar is AppKit's own NSTextFinder UI,
        // hosted by the enclosing scroll view; its match highlight rides on
        // temporary attributes, so LivePreviewStyler's full-document restyle
        // doesn't wipe it.
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isEditable = !isReading
        textView.string = text

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        // Solid editor background so the inline title strip and the body read as
        // one continuous region (and the area below the text matches too).
        scroll.drawsBackground = true
        scroll.backgroundColor = EditorPalette.paper
        textView.backgroundColor = EditorPalette.paper

        context.coordinator.textView = textView
        context.coordinator.renderers = renderers
        context.coordinator.vaultRoot = vaultRoot
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.onOpenTag = onOpenTag
        context.coordinator.onFocus = onFocus
        textView.textLayoutManager?.delegate = context.coordinator
        textView.onClick = { [weak coordinator = context.coordinator] idx in
            coordinator?.handleClick(at: idx) ?? false
        }
        textView.isInsideCodeBlock = { [weak coordinator = context.coordinator] offset in
            coordinator?.isInCodeRegion(offset) ?? false
        }
        textView.onBecameFirstResponder = { [weak coordinator = context.coordinator] in coordinator?.onFocus?() }
        textView.onResignedFirstResponder = { [weak coordinator = context.coordinator] in coordinator?.closeLinkCompletion() }
        textView.isClickable = { [weak coordinator = context.coordinator, weak textView] offset in
            guard let coordinator, let textView else { return false }
            return coordinator.clickTargets.isClickable(at: offset, in: textView.string as NSString)
        }
        textView.onHover = { [weak coordinator = context.coordinator] offset, modifiers in
            coordinator?.hover(at: offset, modifiers: modifiers)
        }
        textView.onCommand = { [weak coordinator = context.coordinator] selector in
            coordinator?.handleLinkCompletionCommand(selector) ?? false
        }
        textView.onMoveUpAtTop = { [weak coordinator = context.coordinator] in
            guard let parent = coordinator?.parent, !parent.isReading, let leave = parent.onLeaveTop else { return false }
            leave()
            return true
        }
        // The suggestion list follows its link when the note scrolls.
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.clipViewDidScroll),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.storageDidProcessEditing(_:)),
                                               name: NSTextStorage.didProcessEditingNotification, object: textView.textStorage)
        textView.markBands = { [weak coordinator = context.coordinator] in coordinator?.markBands(in: $0) ?? [] }
        context.coordinator.markChanges(since: beforeOthers)
        context.coordinator.appliedReading = isReading
        context.coordinator.appliedLive = isLive
        context.coordinator.refresh()
        return scroll
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        let sameNote = note != nil && context.coordinator.parent.note === note
        let base = context.coordinator.switchUndo(to: self)
        context.coordinator.sync(with: self)
        if LivePreviewStyler.baseFontSize != fontSize || LivePreviewStyler.lineHeightMultiple != lineHeight
            || LivePreviewStyler.textFont != textFont || LivePreviewStyler.codeFont != codeFont {
            LivePreviewStyler.baseFontSize = fontSize
            LivePreviewStyler.lineHeightMultiple = lineHeight
            LivePreviewStyler.textFont = textFont
            LivePreviewStyler.codeFont = codeFont
            textView.font = LivePreviewStyler.baseFont
            context.coordinator.needsFullRestyle = true
            context.coordinator.widgetMeasures.removeAll()
            context.coordinator.refresh()
        }
        (textView as? ClickableTextView)?.maxLineWidth = maxLineWidth
        // NSString's comparison of the code units, not String's Unicode-aware one:
        // this runs on every SwiftUI update of the editor — every keystroke — and
        // String's `!=` walked a long note ten times slower.
        let textWasReplaced = !(textView.string as NSString).isEqual(to: text)
        // The same note, changed somewhere else (another app, the other pane): the
        // view and the caret stay with their lines.
        var held: (offset: Int, delta: CGFloat)?
        if textWasReplaced {
            let selection = textView.selectedRange()
            let shift = sameNote ? TextShift(from: textView.string, to: text) : nil
            if let shift, let top = context.coordinator.scrollAnchor() { held = (shift.new(top.offset), top.delta) }
            if let base { context.coordinator.takeDiskText(text, over: base) } else { textView.string = text }
            if let shift {
                let start = shift.new(selection.location)
                textView.setSelectedRange(NSRange(location: start, length: max(0, shift.new(NSMaxRange(selection)) - start)))
            }
            context.coordinator.needsFullRestyle = true
            context.coordinator.refresh()
        }
        context.coordinator.markChanges(since: beforeOthers)
        // After the swap above: a tab switch hands over a new note and possibly a
        // new mode at once, and the old note's top line means nothing in the new one.
        if context.coordinator.appliedReading != isReading {
            context.coordinator.setReading(isReading, holdingView: !textWasReplaced && cursorOffset == nil)
        }
        if context.coordinator.appliedLive != isLive {
            context.coordinator.appliedLive = isLive
            if isLive { context.coordinator.becameLive() }
        }
        // Every split pane is bound to the same pending jump, but its offset is
        // meant for the active pane's text; an inactive editor applying it would
        // land wrong and take focus, switching the active pane.
        let length = (textView.string as NSString).length
        if isLive, let offset = cursorOffset,
           let tv = nsView.documentView as? NSTextView {
            let clamped = max(0, min(offset, length))
            tv.setSelectedRange(NSRange(location: clamped, length: 0))
            if let top = jumpTopLine {
                context.coordinator.scrollToTop(max(0, min(top, length)), delta: jumpTopDelta)
            } else if jumpsToTop {
                context.coordinator.scrollLineToTop(at: clamped)
            } else {
                tv.scrollRangeToVisible(NSRange(location: clamped, length: 0))
                context.coordinator.revealCaretAfterLayout()
            }
            tv.window?.makeFirstResponder(tv)
            DispatchQueue.main.async { self.cursorOffset = nil }
        } else if !context.coordinator.appliedStart, startCaret != nil || startTopLine != nil {
            // Not focused, not a jump: just this editor's view of its own note.
            if let caret = startCaret { textView.setSelectedRange(NSRange(location: max(0, min(caret, length)), length: 0)) }
            if let top = startTopLine { context.coordinator.scrollToTop(max(0, min(top, length)), delta: startTopDelta) }
            else { textView.scrollRangeToVisible(textView.selectedRange()) }
        } else if let held {
            context.coordinator.scrollToTop(held.offset, delta: held.delta)
        }
        context.coordinator.appliedStart = true
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public final class Coordinator: NSObject, NSTextViewDelegate, NSTextLayoutManagerDelegate {
        var parent: MarkdownEditorView
        public weak var textView: NSTextView?
        var renderers: RendererRegistry?
        var vaultRoot: URL?
        var onOpenLink: ((String) -> Void)?
        var onOpenTag: ((String) -> Void)?
        var onFocus: (() -> Void)?
        private var overlays: [String: NSHostingView<AnyView>] = [:]
        /// Full UTF-16 ranges (incl. fences) of fenced code blocks, kept fresh by
        /// restyle() for the layout-fragment background fill. Sorted and disjoint.
        private var codeRegions: [Range<Int>] = [] { didSet { slabInsets.removeAll() } }
        /// `slabInset(forBlockAt:)` by block start, for the regions above: every
        /// line of a block asks when it's laid out.
        private var slabInsets: [Int: CGFloat] = [:]
        /// UTF-16 ranges currently shown as rendered widgets (code renderers,
        /// images, HR), kept fresh by updateWidgets() so a click on one snaps the
        /// caret to the block start instead of a hit-test guess on collapsed text.
        private var widgetRegions: [Range<Int>] = []
        /// Where a line's marker goes: what to draw, and how far into the line the
        /// raw marker sits (past any indent, so nested items draw in the right place).
        struct MarkerPlacement { let kind: MarkerKind; let charIndex: Int }
        /// Paragraph-start offset → marker to draw (bullet/checkbox), caret-aware.
        private var markerLines: [Int: MarkerPlacement] = [:]

        init(_ parent: MarkdownEditorView) {
            self.parent = parent
            super.init()
            // A block renderer (e.g. mermaid) reports its real height asynchronously;
            // re-measure and re-reserve when that happens.
            NotificationCenter.default.addObserver(self, selector: #selector(widgetDidResize),
                                                   name: .hanjiWidgetDidResize, object: nil)
            // ⌘Z / ⇧⌘Z change the text without a textDidChange reaching us, so the
            // note would keep the undone text (and a later update would put it back).
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(undoRedoDidChange(_:)),
                                                       name: name, object: nil)
            }
        }

        @objc private func undoRedoDidChange(_ notification: Notification) {
            guard let textView, parent.isLive,
                  let manager = notification.object as? UndoManager, manager === textView.undoManager,
                  !(textView.string as NSString).isEqual(to: parent.text) else { return }
            parent.text = textView.string
            // Restyle one runloop hop later, as for selection changes: AppKit is
            // still settling the caret after the undo.
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }

        /// Each note's undo, for as long as the note is open. The text view's own
        /// would be the window's: shared by every note this editor shows and by
        /// the other pane, so ⌘Z took the letters typed in one note out of another.
        private let undoByNote = NSMapTable<AnyObject, NoteUndo>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                                 valueOptions: .strongMemory)
        private final class NoteUndo {
            let manager = UndoManager()
            /// The note as it was when the editor went on to another one.
            var textWhenLeft: String?
            /// The version from disk the steps go up to.
            var diskRevision = 0
        }
        private lazy var undo = undo(for: parent.note)

        private func undo(for note: AnyObject?) -> NoteUndo {
            let key = note ?? self
            if let kept = undoByNote.object(forKey: key) { return kept }
            let new = NoteUndo()
            undoByNote.setObject(new, forKey: key)
            return new
        }

        public func undoManager(for view: NSTextView) -> UndoManager? { undo.manager }

        /// Before the editor takes `view`'s note and text. An undo step is a range
        /// and the text to put there, so it only fits the text it was made in. A
        /// newer version from disk goes on top of the steps there are: this
        /// returns the text they fit, for `takeDiskText`. A note that changed any
        /// other way (typing in the other pane) starts over with nothing to undo.
        func switchUndo(to view: MarkdownEditorView) -> String? {
            guard let textView else { return nil }
            let shown = textView.string
            let next = undo(for: view.note)
            let isNew = view.diskRevision != next.diskRevision
            next.diskRevision = view.diskRevision
            let fits = next === undo ? shown : next.textWhenLeft
            if next !== undo {
                textView.breakUndoCoalescing()
                undo.textWhenLeft = shown
                next.textWhenLeft = nil
                undo = next
            }
            if let fits, (fits as NSString).isEqual(to: view.text) { return nil }
            textView.breakUndoCoalescing()
            if let fits, isNew { return fits }
            next.manager.removeAllActions()
            return nil
        }

        /// Make `base` into `text`, a version from disk, as one undoable edit.
        func takeDiskText(_ text: String, over base: String) {
            guard let textView, let storage = textView.textStorage else { return }
            if !(textView.string as NSString).isEqual(to: base) { textView.string = base }
            let edits = LineDiff(from: base, to: text).edits
            let wasEditable = textView.isEditable
            textView.isEditable = true               // reading mode
            isTakingDiskText = true
            defer { textView.isEditable = wasEditable; isTakingDiskText = false }
            if textView.shouldChangeText(inRanges: edits.map { NSValue(range: $0.range) },
                                         replacementStrings: edits.map(\.text)) {
                storage.beginEditing()
                for edit in edits.reversed() { storage.replaceCharacters(in: edit.range, with: edit.text) }
                storage.endEditing()
                textView.didChangeText()
                if parent.beforeOthers != nil { undo.manager.setActionName("Change by Another App") }
                textView.breakUndoCoalescing()
            }
            if !(textView.string as NSString).isEqual(to: text) {
                textView.string = text
                undo.manager.removeAllActions()
            }
        }
        /// The note already has the text being put in the view.
        private var isTakingDiskText = false

        // MARK: What another app changed

        /// The changed lines, kept in place as the text is edited around them.
        private(set) var changeMarks: [Range<Int>] = []
        private var markedSince: (before: String, revision: Int, note: ObjectIdentifier?)?

        /// Mark what's different from `before`; nil takes the marks away.
        func markChanges(since before: String?) {
            guard let textView else { return }
            guard let before else {
                guard markedSince != nil else { return }
                markedSince = nil
                changeMarks = []
                textView.needsDisplay = true
                return
            }
            let state = (before, parent.diskRevision, parent.note.map(ObjectIdentifier.init))
            if let markedSince, markedSince == state { return }
            markedSince = state
            changeMarks = LineDiff(from: before, to: textView.string).changedRanges.filter { !$0.isEmpty }
            textView.needsDisplay = true
        }

        /// Where the marked lines are in the part of the view being drawn: bands
        /// across the column. Only looks at lines already laid out.
        func markBands(in dirty: NSRect) -> [NSRect] {
            guard !changeMarks.isEmpty, let textView, let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager else { return [] }
            let origin = textView.textContainerOrigin
            let top = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(0, dirty.minY - origin.y)))?.rangeInElement.location
            var bands: [NSRect] = []
            tlm.enumerateTextLayoutFragments(from: top ?? tlm.documentRange.location) { fragment in
                let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                guard frame.minY < dirty.maxY else { return false }
                let start = tcs.offset(from: tcs.documentRange.location, to: fragment.rangeInElement.location)
                let end = tcs.offset(from: tcs.documentRange.location, to: fragment.rangeInElement.endLocation)
                if changeMarks.contains(where: { $0.lowerBound < end && start < $0.upperBound }) {
                    bands.append(NSRect(x: origin.x - 8, y: frame.minY, width: textView.bounds.width - (origin.x - 8) * 2, height: frame.height))
                }
                return true
            }
            return bands
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            linkPopup.close()
        }

        /// Take the latest values SwiftUI handed the view — `parent` included: it
        /// carries the text binding, which in split view changes as focus moves
        /// between panes. A stale one sends edits to another note's buffer.
        lazy var linkPreview = LinkPreviewController(coordinator: self)
        let clickTargets = ClickTargets()
        /// Whether a click at `offset` acts on something (for the pointer).
        public func isClickable(at offset: Int) -> Bool {
            guard let textView else { return false }
            return clickTargets.isClickable(at: offset, in: textView.string as NSString)
        }
        /// The pointer rests at `offset` (nil: it left) with `modifiers` held.
        public func hover(at offset: Int?, modifiers: NSEvent.ModifierFlags) {
            linkPreview.hover(at: offset, modifiers: modifiers)
        }
        public var isPreviewShown: Bool { linkPreview.isShown }

        public func sync(with view: MarkdownEditorView) {
            parent = view
            renderers = view.renderers
            vaultRoot = view.vaultRoot
            onOpenLink = view.onOpenLink
            onOpenTag = view.onOpenTag
            onFocus = view.onFocus
        }

        /// `isLive` as last applied, to catch this editor's pane taking focus.
        var appliedLive = true
        /// The start position has had its one chance (the first update).
        var appliedStart = false

        /// This editor's pane took focus (a click in its text, its tab) and the
        /// note it shows became the live one, with no jump: it stays scrolled
        /// where it was, caret included. Tell the app where that is (outline,
        /// Back), and take the keyboard from the other pane's editor, which now
        /// shows a snapshot that couldn't save what's typed. A title field being
        /// edited keeps it.
        func becameLive() {
            guard let textView else { return }
            if let other = textView.window?.firstResponder as? ClickableTextView, other !== textView {
                textView.window?.makeFirstResponder(textView)
            }
            if !textView.hasMarkedText() { parent.onCaretMove?(textView.selectedRange().location) }
            reportViewportTop()
        }

        @objc private func widgetDidResize() {
            widgetMeasures.removeAll()
            DispatchQueue.main.async { [weak self] in self?.updateWidgets() }
        }

        struct WidgetSpec {
            let key: String; let region: Range<Int>; let view: AnyView
            /// Tallest the widget may reserve; a table runs as long as it is.
            var maxHeight: CGFloat = 600
        }

        private var widgetUpdateScheduled = false
        /// Set by an edit or a jump: once the widget pass has laid the document
        /// out for real, bring the caret back into view. AppKit scrolls to the
        /// caret right away, while the lines around it may still be estimated —
        /// after a paste or a jump deep into a long note that left it off screen.
        /// Only after an edit or a jump, so scrolling away from the caret isn't undone.
        private var revealCaret = false

        func revealCaretAfterLayout() {
            revealCaret = true
            scheduleWidgetUpdate()
        }

        func refresh() {
            EditorMetrics.refreshes += 1
            restyle()
            settleLayoutBelowCaret()
            scheduleWidgetUpdate()
            if !changeMarks.isEmpty { textView?.needsDisplay = true }   // the bands move with their lines
        }

        /// Lay out from the caret's line to the end now, not in the deferred widget
        /// pass. Until then the lines below are measured provisionally, so the
        /// document height AppKit sizes and scrolls against right after a keystroke
        /// is a few points off from the real one — typing at the end of a note
        /// (pinned to its bottom edge) scrolled down on Return and back up on the
        /// next key, shaking the lines at the bottom. Restyles only invalidate what
        /// changed (LivePreviewStyler.commit), so this re-lays out a few lines.
        /// The text column moved (readable width, window resized): overlays are
        /// placed from its origin, so place them again.
        func columnDidMove() { scheduleWidgetUpdate() }

        private func settleLayoutBelowCaret() {
            // Not before the view is in a window: laying the note out at no width
            // is wasted work (and made fragments that kept that width).
            guard let tv = textView, tv.window != nil, let tlm = tv.textLayoutManager,
                  let tcs = tlm.textContentManager as? NSTextContentStorage else { return }
            layOutNote(tlm, tcs)
        }

        /// Lay the whole note out, and make the text view as tall as the result.
        /// Laying out here, outside TextKit's own viewport pass, doesn't resize the
        /// view itself: its height could stay at an earlier estimate with the real
        /// lines below its bottom, out of reach of the caret and the scroller.
        private func layOutNote(_ tlm: NSTextLayoutManager, _ tcs: NSTextContentStorage) {
            tlm.ensureLayout(for: tcs.documentRange)
            guard let textView else { return }
            // Rounded up to whole pixels, as AppKit sizes it: left fractional, the
            // two disagreed by up to a pixel — a whole point on a 1× screen — and
            // typing at the end of a note nudged the view up and down by it.
            let scale = textView.window?.backingScaleFactor ?? 1
            let used = tlm.usageBoundsForTextContainer.maxY + textView.textContainerInset.height * 2
            let height = max((used * scale).rounded(.up) / scale, textView.enclosingScrollView?.contentSize.height ?? 0)
            if abs(textView.frame.height - height) > 0.01 {
                textView.setFrameSize(NSSize(width: textView.frame.width, height: height))
            }
        }

        /// Coalesce widget rebuilds: `updateWidgets` forces a full-document layout,
        /// so running it once per keystroke stutters typing. Collapse bursts into
        /// one pass on the next runloop tick.
        private func scheduleWidgetUpdate() {
            guard !widgetUpdateScheduled else { return }
            widgetUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.widgetUpdateScheduled = false
                self?.updateWidgets()
            }
        }

        /// Whether the last restyle already covers the text and caret line as they
        /// are. A keystroke reports the selection move before `textDidChange`,
        /// against a paragraph that has since grown, so the selection hop found a
        /// "new" caret line and restyled a second time for nothing.
        private var isStyledAsShown: Bool {
            guard !needsFullRestyle, let textView, let styledText, let styledCaretParagraph else { return false }
            let current = textView.string as NSString
            return current.length == styledText.length && current.isEqual(to: styledText as String)
                && current.paragraphRange(for: textView.selectedRange()) == styledCaretParagraph
        }

        /// The text as of the last restyle, and the caret's paragraph then: what an
        /// edit or a caret move is measured against, to restyle only what it touched.
        private var styledText: NSString?
        private var styledCaretParagraph: NSRange?
        /// The code ranges as of the last restyle.
        private var styledCodeRanges: [Range<Int>] = []
        /// Restyle everything next time (first load, font size, text replaced).
        var needsFullRestyle = true
        /// The mode the text view was last set up for (see `setReading`).
        var appliedReading = false
        /// The selection whose lines show their source: the text view's, or nil in
        /// reading mode, where no line does. Change tracking (`dirtyParagraphs`,
        /// `isStyledAsShown`) keeps following the real caret.
        private var revealSelection: NSRange? { parent.isReading ? nil : textView?.selectedRange() }

        /// The line at the top of the view, and how far past its top the view is
        /// scrolled, taken before a mode switch restyles the note; the next widget
        /// pass puts it back once the lines above have their new heights.
        private var pendingScrollAnchor: (offset: Int, delta: CGFloat)?

        /// Put the line holding `offset` at the top of the view. Through the scroll
        /// anchor the widget pass restores, so it lands right even while the lines
        /// above still have estimated heights.
        func scrollLineToTop(at offset: Int) {
            guard let textView else { return }
            let line = (textView.string as NSString).lineRange(for: NSRange(location: offset, length: 0)).location
            scrollToTop(line, delta: 0)
        }

        /// Put the wrapped line holding `offset` at the top, scrolled `delta`
        /// points into it — a top as `scrollAnchor` reports it — once the widget
        /// pass has laid the note out for real.
        func scrollToTop(_ offset: Int, delta: CGFloat) {
            pendingScrollAnchor = (offset: offset, delta: delta)
            scheduleWidgetUpdate()
        }

        /// Where the view is: the offset where the wrapped line at its top edge
        /// starts, and how far past that line's top it's scrolled. The line, not
        /// its paragraph (a layout fragment is a whole paragraph): coming back to
        /// a long paragraph's start moved the view up by up to its height.
        func scrollAnchor() -> (offset: Int, delta: CGFloat)? {
            guard let tv = textView, let tlm = tv.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
            let y = tv.visibleRect.minY - tv.textContainerOrigin.y
            guard let frag = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(0, y) + 1)) else { return nil }
            let start = tcs.offset(from: tcs.documentRange.location, to: frag.rangeInElement.location)
            let intoFragment = y - frag.layoutFragmentFrame.minY
            guard let line = frag.textLineFragments.last(where: { $0.typographicBounds.minY <= intoFragment })
            else { return (start, intoFragment) }
            return (start + line.characterRange.location, intoFragment - line.typographicBounds.minY)
        }

        private func restore(_ anchor: (offset: Int, delta: CGFloat), _ tlm: NSTextLayoutManager, _ tcs: NSTextContentStorage) {
            guard let tv = textView, let loc = tcs.location(tcs.documentRange.location, offsetBy: anchor.offset),
                  let frag = tlm.textLayoutFragment(for: loc) else { return }
            let intoParagraph = anchor.offset - tcs.offset(from: tcs.documentRange.location, to: frag.rangeInElement.location)
            let lineTop = frag.textLineFragments.last(where: { $0.characterRange.location <= intoParagraph })?
                .typographicBounds.minY ?? 0
            // Within the fragment: past its last line is the room a widget reserves.
            let delta = min(anchor.delta, frag.layoutFragmentFrame.height - lineTop)
            tv.scroll(NSPoint(x: 0, y: frag.layoutFragmentFrame.minY + lineTop + delta + tv.textContainerOrigin.y))
        }

        /// Reading mode on or off: every line rendered, and the text view read-only.
        /// A composition in progress is committed first — the full restyle below
        /// must never run over marked text — and the top line stays where it is,
        /// unless `holdingView` is false: a new note or a pending caret jump says
        /// where the view belongs.
        func setReading(_ reading: Bool, holdingView: Bool) {
            guard let textView else { return }
            linkPreview.close()
            appliedReading = reading
            if textView.hasMarkedText() {
                textView.unmarkText()
                // Out of the SwiftUI update this runs in. The binding is taken now:
                // by the time the hop runs, `parent` may belong to another tab.
                let committed = textView.string
                let binding = parent.$text
                DispatchQueue.main.async {
                    if binding.wrappedValue != committed { binding.wrappedValue = committed }
                }
            }
            // A second switch before the widget pass keeps the first anchor, the
            // one taken against the layout the user was looking at.
            pendingScrollAnchor = holdingView ? (pendingScrollAnchor ?? scrollAnchor()) : nil
            textView.isEditable = !reading
            closeLinkCompletion()
            needsFullRestyle = true
            refresh()
            // Caret moves while reading don't update this, and the restyle above
            // just styled the current caret line.
            lastCaretParagraph = (textView.string as NSString).paragraphRange(for: textView.selectedRange())
        }
        /// Spans and code blocks, remembered per line (see TokenizerCache).
        private let tokenizer = TokenizerCache()

        /// Inline styling + caret-aware marker hiding (Live Preview) — for the
        /// paragraphs an edit or caret move touched, or the whole note when the
        /// change can reach past them (see `dirtyParagraphs`). Restyling every
        /// paragraph on every keystroke made typing in a long note slow: 135ms a key
        /// at 4,000 lines in a release build, nearly all of it re-applying and
        /// re-comparing attributes nothing had changed.
        func restyle(also extra: [NSRange] = []) {
            guard let textView, let storage = textView.textStorage else { return }
            let text = NSString(string: storage.string)
            // Line-by-line cache: after an edit only changed lines are tokenized.
            let spans = tokenizer.spans(in: storage.string)
            let regions = tokenizer.codeBlockRegions
            codeRegions = tokenizer.codeRanges                            // unclosed fences too
            let sel = textView.selectedRange()
            let reveal = revealSelection
            let selection = reveal.map { $0.location..<NSMaxRange($0) }
            let deco = Decorator.decorations(spans: spans, selection: selection)
            let caretParagraph = text.paragraphRange(for: sel)
            let everything = NSRange(location: 0, length: text.length)
            var scopes = needsFullRestyle ? [everything]
                : dirtyParagraphs(in: text, caret: caretParagraph, regions: regions) ?? [everything]
            if scopes != [everything], !extra.isEmpty {
                scopes = Self.merged(scopes + extra.compactMap { r -> NSRange? in
                    let lo = min(max(0, r.location), text.length), hi = min(max(lo, NSMaxRange(r)), text.length)
                    return text.paragraphRange(for: NSRange(location: lo, length: hi - lo))
                })
            }
            needsFullRestyle = false
            if scopes == [everything] { EditorMetrics.fullRestyles += 1 }
            EditorMetrics.restyledCharacters += scopes.reduce(0) { $0 + $1.length }
            for scope in scopes where scope.length > 0 {
                restyle(scope, of: storage, text: text, deco: deco, regions: regions,
                        spans: spans, sel: reveal, caret: selection)
            }
            markerLines = markerPlacements(spans: spans, sel: reveal, text: text)
            styledText = text
            styledCaretParagraph = caretParagraph
            styledCodeRanges = codeRegions
            // The next line typed is body text until restyled: give it the body
            // metrics now (NSTextView otherwise carries whatever it picked up, e.g.
            // a rule's reserved height or no paragraph style at all).
            textView.typingAttributes = LivePreviewStyler.typingAttributes
        }

        /// Style one paragraph-aligned stretch on a copy and commit what changed
        /// (LivePreviewStyler.commit): rewriting unchanged ranges throws away their
        /// layout, and the viewport jumps as TextKit 2 falls back to estimated heights.
        private func restyle(_ scope: NSRange, of storage: NSTextStorage, text: NSString, deco: DecorationSet,
                             regions: [CodeBlockRegion], spans: [MarkSpan], sel: NSRange?, caret: Range<Int>?) {
            let range = scope.location..<NSMaxRange(scope)
            let local = NSTextStorage(attributedString: storage.attributedSubstring(from: scope))
            LivePreviewStyler.apply(deco.clipped(to: range), to: local)
            let inside = regions.filter { $0.full.lowerBound >= range.lowerBound && $0.full.upperBound <= range.upperBound }
                .map { r in CodeBlockRegion(language: r.language,
                                            body: (r.body.lowerBound - scope.location)..<(r.body.upperBound - scope.location),
                                            full: (r.full.lowerBound - scope.location)..<(r.full.upperBound - scope.location)) }
            LivePreviewStyler.highlightCode(inside, in: local)
            hideFences(inside.filter { region in
                let start = region.full.lowerBound + scope.location
                let end = region.full.upperBound + scope.location
                return !intersects(start..<end, caret)
            }, in: local)
            hideMarkers(spans: spans, sel: sel, text: text, in: local, offset: scope.location)
            reapplyReservations(in: local, text: text, caret: caret, offset: scope.location)
            LivePreviewStyler.commit(local, to: storage, at: scope.location)
        }

        /// Paragraph-aligned ranges of the current text that an edit or caret move
        /// since the last restyle touched: the changed paragraphs and the caret's
        /// old and new paragraphs (markers only show on the caret's line), widened
        /// to whole code blocks (highlighting runs over a block). nil when the change
        /// can restyle lines beyond those — a fence, a `---` line or a `>` line
        /// opens or closes a block that runs on — so the whole note is restyled.
        private func dirtyParagraphs(in text: NSString, caret: NSRange, regions: [CodeBlockRegion]) -> [NSRange]? {
            guard let old = styledText, let oldCaret = styledCaretParagraph else { return nil }
            let (oldChanged, newChanged) = Self.changedRanges(old, text)
            let edited = oldChanged.length > 0 || newChanged.length > 0
            var ranges = [caret]
            if edited {
                let oldParas = Self.paragraphs(touching: oldChanged, in: old)
                let newParas = Self.paragraphs(touching: newChanged, in: text)
                if Self.isStructural(old.substring(with: oldParas)) || Self.isStructural(text.substring(with: newParas)) {
                    return nil
                }
                // An edit can change what's code away from itself: taking a list
                // marker off turns the fence nested under it back into text.
                if Self.codeMovedBeyond(old: styledCodeRanges, new: codeRegions, oldEdit: oldParas, newEdit: newParas,
                                        delta: text.length - old.length) {
                    return nil
                }
                ranges.append(newParas)
            }
            // The caret's old paragraph, carried through the edit (one overlapping
            // the edit is already inside the changed paragraphs).
            if NSMaxRange(oldCaret) <= oldChanged.location || !edited {
                ranges.append(oldCaret)
            } else if oldCaret.location >= NSMaxRange(oldChanged) {
                ranges.append(NSRange(location: oldCaret.location + text.length - old.length, length: oldCaret.length))
            }
            let widened = ranges.compactMap { r -> NSRange? in
                guard NSMaxRange(r) <= text.length else { return nil }
                var lo = r.location, hi = NSMaxRange(r)
                for region in regions where region.full.lowerBound <= hi && lo <= region.full.upperBound {
                    lo = min(lo, region.full.lowerBound); hi = max(hi, region.full.upperBound)
                }
                return text.paragraphRange(for: NSRange(location: lo, length: hi - lo))
            }
            return Self.merged(widened)
        }

        /// Ranges sorted and overlapping or touching ones joined.
        static func merged(_ ranges: [NSRange]) -> [NSRange] {
            var out: [NSRange] = []
            for r in ranges.sorted(by: { $0.location < $1.location }) {
                if let last = out.last, r.location <= NSMaxRange(last) {
                    out[out.count - 1] = NSUnionRange(last, r)
                } else {
                    out.append(r)
                }
            }
            return out
        }

        /// The paragraphs a change touches, through the one its end sits in: Return
        /// inserts a newline, and `paragraphRange(for:)` of that newline stops at
        /// it — leaving out the line it split off, and the edit's length change
        /// read off these ranges came out wrong (a code block below then looked
        /// moved, and every Return restyled the whole note).
        static func paragraphs(touching change: NSRange, in text: NSString) -> NSRange {
            let paras = text.paragraphRange(for: change)
            guard NSMaxRange(change) < text.length, NSMaxRange(change) >= NSMaxRange(paras) else { return paras }
            return NSUnionRange(paras, text.paragraphRange(for: NSRange(location: NSMaxRange(change), length: 0)))
        }

        /// Whether the code ranges clear of an edit differ before and after it
        /// (those after it shifted by `delta`, the text's length change).
        static func codeMovedBeyond(old: [Range<Int>], new: [Range<Int>], oldEdit: NSRange, newEdit: NSRange, delta: Int) -> Bool {
            func clear(_ ranges: [Range<Int>], of edit: NSRange, shift: Int) -> [Range<Int>] {
                ranges.compactMap { r in
                    if r.upperBound < edit.location { return r }
                    if r.lowerBound > NSMaxRange(edit) { return (r.lowerBound + shift)..<(r.upperBound + shift) }
                    return nil
                }
            }
            return clear(old, of: oldEdit, shift: delta) != clear(new, of: newEdit, shift: 0)
        }

        /// Where two texts differ: the common prefix and suffix trimmed off, as a
        /// range in each.
        static func changedRanges(_ old: NSString, _ new: NSString) -> (old: NSRange, new: NSRange) {
            let oldLength = old.length, newLength = new.length
            var a = [unichar](repeating: 0, count: oldLength)
            var b = [unichar](repeating: 0, count: newLength)
            old.getCharacters(&a, range: NSRange(location: 0, length: oldLength))
            new.getCharacters(&b, range: NSRange(location: 0, length: newLength))
            let shorter = min(oldLength, newLength)
            var prefix = 0
            while prefix < shorter && a[prefix] == b[prefix] { prefix += 1 }
            var suffix = 0
            while suffix < shorter - prefix && a[oldLength - 1 - suffix] == b[newLength - 1 - suffix] { suffix += 1 }
            return (NSRange(location: prefix, length: oldLength - suffix - prefix),
                    NSRange(location: prefix, length: newLength - suffix - prefix))
        }

        /// Lines whose change can restyle lines after them: fences (code runs on),
        /// `---` (frontmatter, or a rule), `>` (quotes and callouts run on).
        static func isStructural(_ lines: String) -> Bool {
            (lines as NSString).components(separatedBy: "\n").contains { raw in
                let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
                // Any indent: a fence nested in a list item runs on too.
                return Fence.opening(line, inList: true) != nil || line.trimmingCharacters(in: .whitespaces) == "---"
                    || line.hasPrefix(">")
            }
        }

        /// Heights the widget pass is holding open, so a restyle can put them back.
        /// LivePreviewStyler.apply resets attributes across the whole document, which
        /// wipes them — the document collapses by however much the widgets were
        /// holding open, and the next widget pass re-opens it. Every caret move
        /// bounced the layout that way, throwing whatever sits below a widget (the
        /// caret included) around the viewport.
        /// Each entry carries the source it was measured from, so a reservation is
        /// only put back while that exact text is still sitting at that offset. A
        /// document-length check is not enough: replacing `---` with `abc` keeps the
        /// length and would hold a rule's height open over ordinary prose until the
        /// widget pass caught up.
        private var reservations: [(region: Range<Int>, height: CGFloat, source: String)] = []
        /// The text `reservations` were taken from, to carry them through an edit.
        private var reservationsText: NSString?
        /// Each widget's measured height at a width: a widget whose source hasn't
        /// changed isn't re-rendered or re-measured (SwiftUI's fittingSize is the
        /// expensive part of a widget pass). Cleared when a widget reports a new
        /// size and when fonts change.
        var widgetMeasures: [String: (width: CGFloat, height: CGFloat)] = [:]

        /// Put back the reservations inside `storage`, a stretch of `text` starting
        /// at `offset`.
        private func reapplyReservations(in storage: NSTextStorage, text: NSString, caret: Range<Int>?, offset: Int) {
            guard !reservations.isEmpty else { return }
            for r in reservations {
                // A block the caret is inside shows its source instead of its widget.
                guard !intersects(r.region, caret),
                      r.region.lowerBound >= offset, r.region.upperBound <= offset + storage.length else { continue }
                let length = r.region.upperBound - r.region.lowerBound
                guard r.region.lowerBound + length <= text.length,
                      text.substring(with: NSRange(location: r.region.lowerBound, length: length)) == r.source
                else { continue }   // edited since: the widget pass re-measures it
                reserve(region: (r.region.lowerBound - offset)..<(r.region.upperBound - offset),
                        height: r.height, in: storage)
            }
        }

        /// Outside the edited block, a code block's fence lines (```lang and the closing ```)
        /// drawn invisible. Only the glyphs go — the lines keep their height, so
        /// the slab reads as padding around the code and switching modes doesn't
        /// move anything below the block. `regions` are relative to `storage`.
        private func hideFences(_ regions: [CodeBlockRegion], in storage: NSTextStorage) {
            for r in regions {
                for fence in [r.full.lowerBound..<r.body.lowerBound, r.body.upperBound..<r.full.upperBound]
                where !fence.isEmpty && fence.upperBound <= storage.length {
                    storage.addAttribute(.foregroundColor, value: NSColor.clear,
                                         range: NSRange(location: fence.lowerBound, length: fence.count))
                }
            }
        }

        /// Hide list/task marker glyphs (keeping width so clicks/toggles still map)
        /// inside one restyled stretch; `markerPlacements` records where the
        /// bullets/checkboxes are drawn. Caret-aware: the line being edited shows
        /// its raw `- [ ]` text.
        private func hideMarkers(spans: [MarkSpan], sel: NSRange?, text: NSString, in storage: NSTextStorage, offset: Int) {
            let caretLine = sel.map { text.paragraphRange(for: $0) }
            let window = offset..<(offset + storage.length)
            // Writes land in `storage` (a stretch of `text` starting at `offset`).
            func collapse(_ loc: Int, _ len: Int) {
                guard len > 0, loc >= window.lowerBound, loc + len <= window.upperBound else { return }
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear],
                                      range: NSRange(location: loc - offset, length: len))
            }
            func clearGlyph(_ loc: Int, _ len: Int) {
                guard len > 0, loc >= window.lowerBound, loc + len <= window.upperBound else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.clear, range: NSRange(location: loc - offset, length: len))
            }
            for span in spans where span.line.lowerBound >= window.lowerBound && span.line.lowerBound < window.upperBound {
                if let caretLine, Self.onCaret(span.line, caretLine) { continue }
                let m = Self.firstNonSpace(text, span.line.lowerBound, span.line.upperBound)
                switch span.style {
                case .listItem:
                    clearGlyph(m, 2)              // `- ` invisible (width kept); • drawn over it
                case .task:
                    collapse(m, 2)               // `- `
                    // Keep the width of the whole `[x]`, not just `[x`: the drawn box
                    // is narrower than those three glyphs, so the leftover — plus the
                    // trailing space — becomes the gap between the box and the label.
                    // Collapsing `]` (as before) left the text almost touching it.
                    clearGlyph(m + 2, 3)         // `[x]` kept width = click target; box drawn over
                default:
                    break
                }
            }
        }

        /// Where to draw a bullet or checkbox, for the whole note (lines off the
        /// caret; the caret's line shows its raw `- [ ]`).
        private func markerPlacements(spans: [MarkSpan], sel: NSRange?, text: NSString) -> [Int: MarkerPlacement] {
            let caretLine = sel.map { text.paragraphRange(for: $0) }
            var marks: [Int: MarkerPlacement] = [:]
            for span in spans where !(caretLine.map { Self.onCaret(span.line, $0) } ?? false) {
                let m = Self.firstNonSpace(text, span.line.lowerBound, span.line.upperBound)
                switch span.style {
                case .listItem: marks[span.line.lowerBound] = MarkerPlacement(kind: .bullet, charIndex: m - span.line.lowerBound)
                case .task(let done): marks[span.line.lowerBound] = MarkerPlacement(kind: .task(done), charIndex: m - span.line.lowerBound)
                default: break
                }
            }
            return marks
        }

        private static func onCaret(_ line: Range<Int>, _ caretLine: NSRange) -> Bool {
            let r = NSRange(location: line.lowerBound, length: line.upperBound - line.lowerBound)
            return NSLocationInRange(line.lowerBound, caretLine) || NSIntersectionRange(r, caretLine).length > 0
        }

        private static func firstNonSpace(_ text: NSString, _ from: Int, _ upTo: Int) -> Int {
            var i = from
            while i < upTo, text.character(at: i) == 0x20 || text.character(at: i) == 0x09 { i += 1 }
            return i
        }

        /// Toggle a task checkbox if the click landed on one, also in a read-only
        /// view (reading mode). Returns true if handled.
        /// Inside a fenced code block `- [ ]` is code, so it doesn't toggle. The
        /// toggle goes through the text view's edit path, so ⌘Z takes it back and
        /// textDidChange carries it to the note.
        func toggleCheckbox(at index: Int) -> Bool {
            guard parent.isLive, let textView else { return false }
            let text = textView.string
            guard let t = TaskToggle.toggle(in: text, at: index),
                  !CodeBlockParser.codeRanges(in: text).contains(where: { $0.contains(t.offset) })
            else { return false }
            let range = NSRange(location: t.offset, length: 1)
            // A read-only view (reading mode) still lets a checkbox through, so the
            // text view is made editable for just this change, which then is an
            // ordinary edit with an undo entry; otherwise it already is editable.
            let wasEditable = textView.isEditable
            textView.isEditable = true
            defer { textView.isEditable = wasEditable }
            guard textView.shouldChangeText(in: range, replacementString: t.replacement) else { return false }
            textView.textStorage?.replaceCharacters(in: range, with: t.replacement)
            textView.didChangeText()
            // The click didn't move the caret, so the view must stay where the user
            // is reading rather than scroll back to it.
            revealCaret = false
            return true
        }

        /// Handle a mouse click before NSTextView's default caret placement.
        /// Checkbox toggles win first; a click on a rendered widget snaps the
        /// caret to the block's first line (so revealing the source is
        /// predictable, not a hit-test guess against the collapsed text behind
        /// the overlay). Returns true when handled (skip the default placement).
        public func handleClick(at index: Int) -> Bool {
            linkPreview.close()
            if toggleCheckbox(at: index) { return true }
            // A footnote mark jumps to its definition, and a definition's label back.
            if let textView, let target = Footnotes.jumpTarget(at: index, in: textView.string) {
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: target, length: 0))
                scrollLineToTop(at: target)
                return true
            }
            // Clicking a #tag searches for it.
            if let onOpenTag, let text = textView?.string,
               let tag = Tags.occurrences(in: text).first(where: { $0.range.contains(index) }) {
                onOpenTag(tag.name)
                return true
            }
            // Clicking a wiki/markdown link follows it (Obsidian-style).
            if let onOpenLink, let text = textView?.string,
               let ref = LinkParser.links(in: text).first(where: { $0.range.lowerBound <= index && index < $0.range.upperBound }) {
                onOpenLink(ref.target)
                return true
            }
            // And one to a web page opens it.
            if let onOpenURL = parent.onOpenURL, let text = textView?.string,
               let link = WebLinks.links(in: text).first(where: { $0.range.contains(index) }) {
                onOpenURL(link.url)
                return true
            }
            if !parent.isReading,
               let region = widgetRegions.first(where: { $0.lowerBound <= index && index < $0.upperBound }),
               let textView {
                textView.window?.makeFirstResponder(textView)
                textView.setSelectedRange(NSRange(location: region.lowerBound, length: 0))
                return true
            }
            return false
        }

        /// Render block widgets (code-block renderers + images) as inline overlays,
        /// reserving the height each needs and hiding the raw source behind them.
        func updateWidgets() {
            guard let textView else { return }
            defer { if !changeMarks.isEmpty { textView.needsDisplay = true } }
            let tlm = textView.textLayoutManager
            let tcs = tlm?.textContentManager as? NSTextContentStorage
            guard let tlm, let tcs, let storage = textView.textStorage else { clearOverlays(); return }

            let caret = revealSelection.map { $0.location..<NSMaxRange($0) }
            let nstext = textView.string as NSString

            var specs: [WidgetSpec] = []
            // The restyle just parsed this text; reuse what it found if unchanged.
            let unchanged = styledText.map { $0.isEqual(to: textView.string) } ?? false
            if let registry = renderers {
                for region in unchanged ? tokenizer.codeBlockRegions : CodeBlockParser.regions(in: textView.string) {
                    guard let renderer = registry.renderer(for: region.language) else { continue }
                    if intersects(region.full, caret) { continue }
                    let body = region.bodyText(in: nstext)
                    specs.append(WidgetSpec(key: "cb-\(region.language)", region: region.full,
                                            view: renderer.makeView(source: body)))
                }
            }
            let inset = textView.textContainerInset.width
            let width = max(50, textView.bounds.width - inset * 2)
            specs.append(contentsOf: imageWidgets(caret: caret, nstext: nstext))
            specs.append(contentsOf: noteEmbedWidgets(caret: caret, nstext: nstext, width: width))
            specs.append(contentsOf: hrWidgets(caret: caret, nstext: nstext))
            specs.append(contentsOf: tableWidgets(caret: caret, nstext: nstext, width: width,
                                                  codeRanges: unchanged ? tokenizer.codeRanges : nil))
            widgetRegions = specs.map(\.region)   // for click-to-reveal caret snapping

            var live: Set<String> = []
            var placements: [(region: Range<Int>, host: NSHostingView<AnyView>, h: CGFloat)] = []

            // Phase 1: host + measure (fittingSize) + reserve height in the text.
            // A widget is known by its kind, its source and which of the same it
            // is — not its offset, which every keystroke above it changes: keyed
            // by offset, each key rebuilt every widget below it.
            var seen: [String: Int] = [:]
            storage.beginEditing()
            for spec in specs {
                let length = spec.region.upperBound - spec.region.lowerBound
                guard spec.region.lowerBound >= 0, spec.region.lowerBound + length <= nstext.length else { continue }
                let source = nstext.substring(with: NSRange(location: spec.region.lowerBound, length: length))
                let identity = "\(spec.key)|\(source)"
                let key = "\(identity)#\(seen[identity, default: 0])"
                seen[identity, default: 0] += 1
                live.insert(key)
                let host: NSHostingView<AnyView>
                let h: CGFloat
                if let existing = overlays[key], let measured = widgetMeasures[key], measured.width == width {
                    host = existing
                    h = measured.height
                } else {
                    if let existing = overlays[key] { host = existing; host.rootView = spec.view }
                    else {
                        host = PassthroughHostingView(rootView: spec.view); textView.addSubview(host); overlays[key] = host
                        EditorMetrics.widgetViewsCreated += 1
                    }
                    host.frame.size.width = width
                    h = min(max(20, host.fittingSize.height), spec.maxHeight)
                    widgetMeasures[key] = (width, h)
                }
                reserve(region: spec.region, height: h, in: storage)
                placements.append((spec.region, host, h))
            }
            storage.endEditing()
            widgetMeasures = widgetMeasures.filter { live.contains($0.key) }

            let before = reservations, beforeText = reservationsText
            reservations = placements.compactMap { pl in
                let length = pl.region.upperBound - pl.region.lowerBound
                guard pl.region.lowerBound >= 0, pl.region.lowerBound + length <= nstext.length else { return nil }
                let source = nstext.substring(with: NSRange(location: pl.region.lowerBound, length: length))
                return (region: pl.region, height: pl.h, source: source)
            }
            reservationsText = nstext.copy() as? NSString
            // A widget that's gone (a rule edited away, a fence now running over it)
            // leaves its reserved, invisible styling on the text: restyle its lines.
            // The reservations are carried through the edit since the last pass
            // first — matched by offset, a widget below an edit looked gone on every
            // keystroke, and each one restyled the whole note.
            let gone = Self.goneReservations(before, in: beforeText, now: reservations, in: nstext)
            if !gone.isEmpty { restyle(also: gone) }

            // Phase 2: re-layout (heights changed), then position each overlay. The
            // full-document ensureLayout also settles the caret's own line, so don't
            // skip it when there is nothing to place — without it the insertion point
            // is left unpainted after a restyle.
            layOutNote(tlm, tcs)
            // A caret the keyboard moved is kept in view. AppKit scrolls to it at
            // once, against line heights that are still estimates; laid out, the
            // lines above it came out taller or shorter and the caret could end up
            // off screen (arrowing up from the end of a long note left the view
            // behind). Scrolling alone doesn't move the caret, so this never pulls
            // the view back from where someone scrolled it.
            let moved = textView.selectedRange() != lastWidgetPassSelection
            lastWidgetPassSelection = textView.selectedRange()
            if let anchor = pendingScrollAnchor {
                pendingScrollAnchor = nil
                revealCaret = false
                restore(anchor, tlm, tcs)
            } else if revealCaret || (moved && textView.window?.firstResponder === textView && !caretVisible(tlm, tcs)) {
                revealCaret = false
                textView.scrollRangeToVisible(textView.selectedRange())
            }
            updateCodeButtons()
            let origin = textView.textContainerOrigin
            for pl in placements {
                guard let tr = textRange(pl.region, in: tcs) else { continue }
                var rect = CGRect.null
                tlm.enumerateTextSegments(in: tr, type: .standard, options: []) { _, f, _, _ in
                    rect = rect.isNull ? f : rect.union(f); return true
                }
                if rect.isNull { continue }
                pl.host.frame = CGRect(x: origin.x, y: rect.minY + origin.y, width: width, height: pl.h)
            }

            for (key, view) in overlays where !live.contains(key) {
                view.removeFromSuperview()
                overlays[key] = nil
            }
        }

        private var lastWidgetPassSelection = NSRange(location: NSNotFound, length: 0)

        /// Whether the caret's line is inside the visible rect.
        private func caretVisible(_ tlm: NSTextLayoutManager, _ tcs: NSTextContentStorage) -> Bool {
            guard let textView,
                  let start = tcs.location(tcs.documentRange.location, offsetBy: textView.selectedRange().location) else { return true }
            var rect = CGRect.null
            tlm.enumerateTextSegments(in: NSTextRange(location: start), type: .selection, options: []) { _, f, _, _ in
                rect = f; return false
            }
            guard !rect.isNull else { return true }
            let visible = textView.visibleRect.offsetBy(dx: 0, dy: -textView.textContainerOrigin.y)
            return rect.minY >= visible.minY && rect.maxY <= visible.maxY
        }

        /// Image widgets (own-line `![[...]]` / `![alt](path)`), resolved relative
        /// to the vault root and loaded as NSImage.
        func imageWidgets(caret: Range<Int>?, nstext: NSString) -> [WidgetSpec] {
            guard let root = vaultRoot else { return [] }
            var out: [WidgetSpec] = []
            for ref in ImageParser.images(in: nstext as String) {
                if intersects(ref.line, caret) { continue }
                let url = root.appendingPathComponent(ref.path)
                guard let image = NSImage(contentsOf: url) else { continue }
                let view = AnyView(
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 320)
                        .frame(maxWidth: .infinity, alignment: .leading)
                )
                out.append(WidgetSpec(key: "img", region: ref.line, view: view))
            }
            return out
        }

        /// Own-line `![[Note]]`: the note, rendered, as a card. Its text is part
        /// of the key, so an edit to the embedded note redraws the card.
        func noteEmbedWidgets(caret: Range<Int>?, nstext: NSString, width: CGFloat) -> [WidgetSpec] {
            guard let notePreview = parent.notePreview else { return [] }
            return NoteEmbeds.embeds(in: nstext as String).compactMap { embed in
                if intersects(embed.line, caret) { return nil }
                let preview = notePreview(embed.target)
                let view = AnyView(NoteCardView(title: preview?.title ?? embed.target, markdown: preview?.text,
                                                heading: embed.heading, width: width, maxHeight: 400))
                return WidgetSpec(key: "embed-\(preview?.text.hashValue ?? 0)", region: embed.line, view: view, maxHeight: 400)
            }
        }

        /// Horizontal rules (`---` lines) drawn as real divider lines; the raw
        /// text reveals when the caret enters the line, like other widgets.
        func hrWidgets(caret: Range<Int>?, nstext: NSString) -> [WidgetSpec] {
            var out: [WidgetSpec] = []
            for line in HRParser.lines(in: nstext as String) {
                if intersects(line, caret) { continue }
                let view = AnyView(
                    Rectangle()
                        .fill(Color(nsColor: EditorPalette.rule))
                        .frame(height: 1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color(nsColor: EditorPalette.paper))
                )
                out.append(WidgetSpec(key: "hr", region: line, view: view))
            }
            return out
        }

        /// Pipe tables drawn as a grid; like other widgets, the source comes back
        /// while the caret is anywhere in the table.
        func tableWidgets(caret: Range<Int>?, nstext: NSString, width: CGFloat, codeRanges: [Range<Int>]?) -> [WidgetSpec] {
            let tables = codeRanges.map { TableParser.tables(in: nstext as String, codeRanges: $0) } ?? TableParser.tables(in: nstext as String)
            return tables.compactMap { table in
                if intersects(table.range, caret) { return nil }
                return WidgetSpec(key: "tbl", region: table.range,
                                  view: AnyView(TableWidgetView(table: table, width: width)),
                                  maxHeight: .greatestFiniteMagnitude)
            }
        }

        /// The earlier reservations with no match now, carried through the edit
        /// between the two texts: where each one's lines are now. One the edit
        /// touched counts as gone (the widget pass re-measures it), and so does
        /// one whose text or place no longer matches a current reservation.
        static func goneReservations(_ before: [(region: Range<Int>, height: CGFloat, source: String)], in oldText: NSString?,
                                     now: [(region: Range<Int>, height: CGFloat, source: String)], in newText: NSString) -> [NSRange] {
            guard !before.isEmpty else { return [] }
            guard let oldText else { return before.map { NSRange(location: $0.region.lowerBound, length: $0.region.count) } }
            let (oldEdit, newEdit) = changedRanges(oldText, newText)
            let delta = newText.length - oldText.length
            let current = Set(now.map { "\($0.region.lowerBound)|\($0.region.upperBound)|\($0.source)" })
            var gone: [NSRange] = []
            for r in before {
                let lo: Int, hi: Int, untouched: Bool
                if r.region.upperBound <= oldEdit.location { (lo, hi, untouched) = (r.region.lowerBound, r.region.upperBound, true) }
                else if r.region.lowerBound >= NSMaxRange(oldEdit) {
                    (lo, hi, untouched) = (r.region.lowerBound + delta, r.region.upperBound + delta, true)
                } else {
                    lo = min(r.region.lowerBound, newEdit.location)
                    hi = max(r.region.upperBound + delta, NSMaxRange(newEdit))
                    untouched = false
                }
                if untouched && current.contains("\(lo)|\(hi)|\(r.source)") { continue }
                gone.append(NSRange(location: lo, length: max(0, hi - lo)))
            }
            return gone
        }

        /// Reserve `height` for a block: force the first line to that height and
        /// collapse the remaining lines; hide the source (the overlay covers it).
        /// Nothing is written when the block already holds this reservation: every
        /// attribute write throws away that stretch's layout, and rewriting every
        /// widget on each pass cost ~100ms a keystroke in a widget-heavy note.
        private func reserve(region: Range<Int>, height: CGFloat, in storage: NSTextStorage) {
            let ns = storage.string as NSString
            let upper = min(region.upperBound, ns.length)
            guard region.lowerBound < upper else { return }
            var firstEnd = region.lowerBound
            while firstEnd < upper && ns.character(at: firstEnd) != 0x0A { firstEnd += 1 }
            if Self.holdsReservation(storage, from: region.lowerBound, firstEnd: firstEnd, upper: upper, height: height) { return }
            EditorMetrics.reservationWrites += 1
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = height
            p.maximumLineHeight = height
            storage.addAttributes([.paragraphStyle: p, .foregroundColor: NSColor.clear],
                                  range: NSRange(location: region.lowerBound, length: firstEnd - region.lowerBound))
            if firstEnd < upper {
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear],
                                      range: NSRange(location: firstEnd, length: upper - firstEnd))
            }
            // The collapsed lines keep no paragraph spacing: body text's 6pt a line
            // left a gap under a table as tall as it had rows.
            if firstEnd + 1 < upper {
                storage.addAttribute(.paragraphStyle, value: NSParagraphStyle.default,
                                     range: NSRange(location: firstEnd + 1, length: upper - firstEnd - 1))
            }
        }

        /// Whether `storage` already carries the reservation `reserve` would write.
        private static func holdsReservation(_ storage: NSTextStorage, from start: Int, firstEnd: Int, upper: Int,
                                             height: CGFloat) -> Bool {
            if firstEnd > start {
                let attrs = storage.attributes(at: start, effectiveRange: nil)
                guard let p = attrs[.paragraphStyle] as? NSParagraphStyle, p.minimumLineHeight == height,
                      p.maximumLineHeight == height, (attrs[.foregroundColor] as? NSColor) == .clear else { return false }
            }
            if firstEnd < upper {
                guard let font = storage.attribute(.font, at: firstEnd, effectiveRange: nil) as? NSFont,
                      font.pointSize < 0.1 else { return false }
            }
            if firstEnd + 1 < upper {
                guard (storage.attribute(.paragraphStyle, at: firstEnd + 1, effectiveRange: nil) as? NSParagraphStyle)
                        == NSParagraphStyle.default else { return false }
            }
            return true
        }

        // Only visible, closed source blocks need a control. Renderer plugins
        // own their entire surface, including the first line.
        private var codeButtons: [Int: NSButton] = [:]

        private func updateCodeButtons() {
            guard let tv = textView, let layout = tv.textLayoutManager,
                  let content = layout.textContentManager else { return }
            let origin = tv.textContainerOrigin
            let right = tv.bounds.width - origin.x - 10
            let caret = revealSelection.map { $0.location..<NSMaxRange($0) }
            var live = Set<Int>()
            let viewport = layout.textViewportLayoutController.viewportRange
            let first = viewport.map { content.offset(from: content.documentRange.location, to: $0.location) } ?? 0
            let last = viewport.map { content.offset(from: content.documentRange.location, to: $0.endLocation) } ?? Int.max
            for region in tokenizer.codeBlockRegions {
                let start = region.full.lowerBound
                if start > last { break }
                guard start >= first, !intersects(region.full, caret),
                      renderers?.renderer(for: region.language) == nil,
                      let location = content.location(content.documentRange.location, offsetBy: start),
                      let fragment = layout.textLayoutFragment(for: location) else { continue }
                let rect = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
                guard rect.intersects(tv.visibleRect) else { continue }
                live.insert(start)
                let button = codeButtons[start] ?? NSButton(title: "", target: self, action: #selector(copyCode(_:)))
                if button.superview == nil {
                    button.tag = start
                    button.isBordered = false
                    button.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
                    button.contentTintColor = EditorPalette.secondary
                    button.imagePosition = .imageRight
                    button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy code")
                    button.toolTip = "Copy code"
                    button.setAccessibilityLabel("Copy code")
                    tv.addSubview(button)
                    codeButtons[start] = button
                }
                button.title = String(region.language.prefix(20)) + " "
                let width = min(button.fittingSize.width + 6, max(0, right - origin.x))
                button.frame = CGRect(x: right - width, y: rect.minY, width: width, height: min(20, rect.height))
            }
            for (key, button) in codeButtons where !live.contains(key) {
                button.removeFromSuperview()
                codeButtons[key] = nil
            }
        }

        @objc private func copyCode(_ sender: NSButton) {
            guard let tv = textView, let region = CodeBlockParser.regions(in: tv.string)
                .first(where: { $0.full.lowerBound == sender.tag }) else { return }
            let code = region.bodyText(in: tv.string as NSString)
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setString(code, forType: .string) else { return }
            sender.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak sender] in
                sender?.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy code")
            }
        }

        private func clearOverlays() {
            codeButtons.values.forEach { $0.removeFromSuperview() }
            codeButtons.removeAll()
            overlays.values.forEach { $0.removeFromSuperview() }
            overlays.removeAll()
        }

        private func textRange(_ r: Range<Int>, in tcs: NSTextContentStorage) -> NSTextRange? {
            guard let start = tcs.location(tcs.documentRange.location, offsetBy: r.lowerBound),
                  let end = tcs.location(start, offsetBy: r.upperBound - r.lowerBound) else { return nil }
            return NSTextRange(location: start, end: end)
        }

        /// How far in a code block's slab starts: the x of its fence's first
        /// character when the fence is nested in a list item (indented 4+
        /// columns), else 0 — a top-level block's slab spans the column as before.
        private func slabInset(forBlockAt offset: Int) -> CGFloat {
            if let known = slabInsets[offset] { return known }
            // The storage's own string: `textView.string` copies the whole note.
            guard let text = textView?.textStorage?.mutableString, offset < text.length else { return 0 }
            var x: CGFloat = 0, columns = 0, i = offset
            let space = (" " as NSString).size(withAttributes: [.font: LivePreviewStyler.codeFont(ofSize: LivePreviewStyler.baseFontSize - 1)]).width
            let tabStop: CGFloat = 28   // NSParagraphStyle's default tab stops
            while i < text.length {
                let c = text.character(at: i)
                if c == 0x20 { x += space; columns += 1 }
                else if c == 0x09 { x = (floor(x / tabStop) + 1) * tabStop; columns = (columns / 4 + 1) * 4 }
                else { break }
                i += 1
            }
            slabInsets[offset] = columns > 3 ? x : 0
            return columns > 3 ? x : 0
        }

        /// Whether an offset falls inside a fenced code block (fences included).
        /// `codeRegions` is kept fresh by restyle().
        func isInCodeRegion(_ offset: Int) -> Bool {
            codeRegion(containing: offset) != nil
        }

        /// The code block holding `offset`, by binary search: each line asks when
        /// it's laid out, and a scan per line was quadratic in a long note.
        private func codeRegion(containing offset: Int) -> Range<Int>? {
            var low = 0, high = codeRegions.count
            while low < high {
                let mid = (low + high) / 2
                if codeRegions[mid].upperBound <= offset { low = mid + 1 } else { high = mid }
            }
            return low < codeRegions.count && codeRegions[low].contains(offset) ? codeRegions[low] : nil
        }

        /// Carry the code blocks and marker lines through an edit the moment the
        /// storage takes it, before TextKit lays the moved lines out. Both are
        /// offsets, refreshed by restyle(), which waits while an input method is
        /// composing: typing Hangul in a heading above a block moved the blank line
        /// under the heading onto the fence's old offset, it was laid out as code,
        /// and that fragment kept its slab after the restyle — its attributes never
        /// changed, so nothing laid it out again. A bullet got stranded the same way.
        @objc func storageDidProcessEditing(_ note: Notification) {
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
            let edit = storage.editedRange, delta = storage.changeInLength
            let start = edit.location, oldEnd = NSMaxRange(edit) - delta
            func moved(_ offset: Int) -> Int { offset < start ? offset : offset >= oldEnd ? offset + delta : start }
            codeRegions = codeRegions.compactMap { r in
                let lo = moved(r.lowerBound), hi = r.upperBound < start ? r.upperBound
                    : r.upperBound >= oldEnd ? r.upperBound + delta : NSMaxRange(edit)
                return lo < hi ? lo..<hi : nil
            }
            changeMarks = changeMarks.compactMap { r in
                let lo = moved(r.lowerBound), hi = r.upperBound < start ? r.upperBound
                    : r.upperBound >= oldEnd ? r.upperBound + delta : NSMaxRange(edit)
                return lo < hi ? lo..<hi : nil
            }
            markerLines = Dictionary(markerLines.compactMap { line, placement in
                line < start || line >= oldEnd ? (moved(line), placement) : nil
            }, uniquingKeysWith: { first, _ in first })
        }

        /// Inclusive overlap; no caret (reading mode) overlaps nothing.
        private func intersects(_ a: Range<Int>, _ b: Range<Int>?) -> Bool {
            guard let b else { return false }
            return a.lowerBound <= b.upperBound && b.lowerBound <= a.upperBound
        }

        // MARK: [[ link completion

        private let linkPopup = LinkCompletionPopup()
        /// The link being completed, as of the last update.
        private var linkContext: LinkCompletion.Context?
        /// Where Esc put the list away: it stays away until the caret leaves
        /// that link.
        private var dismissedLinkStart: Int?

        /// Open, refresh or close the suggestion list for where the caret is now.
        func updateLinkCompletion() {
            guard let textView, parent.isLive, !parent.isReading, textView.window?.firstResponder === textView,
                  let targets = parent.linkTargets,
                  textView.selectedRange().length == 0,
                  let context = LinkCompletion.context(in: textView.string as NSString,
                                                       caret: textView.selectedRange().location),
                  !isInCodeRegion(context.queryRange.location)
            else { return closeLinkCompletion() }
            if dismissedLinkStart == context.queryRange.location { return closeLinkCompletion(keepDismissal: true) }
            let items = LinkCompletion.suggestions(for: context.query, notes: targets())
            guard !items.isEmpty, let window = textView.window else { return closeLinkCompletion() }
            linkContext = context
            linkPopup.onPick = { [weak self] in self?.acceptLink($0) }
            linkPopup.show(items, below: linkAnchor(context), in: window)
        }

        func closeLinkCompletion(keepDismissal: Bool = false) {
            linkContext = nil
            if !keepDismissal { dismissedLinkStart = nil }
            linkPopup.close()
        }

        /// Screen point under the `[[` the list hangs from.
        private func linkAnchor(_ context: LinkCompletion.Context) -> NSPoint {
            guard let textView else { return .zero }
            let start = NSRange(location: max(0, context.queryRange.location - 2), length: 0)
            let rect = textView.firstRect(forCharacterRange: start, actualRange: nil)
            return NSPoint(x: rect.minX, y: rect.minY)
        }

        @objc func clipViewDidScroll() {
            reportViewportTop()
            linkPreview.close()
            guard let linkContext, linkPopup.isOpen, let window = textView?.window else { return }
            linkPopup.show(linkPopup.model.items, below: linkAnchor(linkContext), in: window)
        }

        private var viewportReportScheduled = false
        /// One report per runloop turn: a scroll gesture sends many bounds changes.
        private func reportViewportTop() {
            guard parent.onViewportTopChange != nil || !codeRegions.isEmpty, !viewportReportScheduled else { return }
            viewportReportScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.viewportReportScheduled = false
                self.updateCodeButtons()
                if self.parent.onViewportTopChange != nil, let top = self.scrollAnchor() { self.parent.onViewportTopChange?(top.offset, top.delta) }
            }
        }

        /// Keys while the list is open: ↑/↓ choose, Return/Tab take, Esc closes.
        func handleLinkCompletionCommand(_ selector: Selector) -> Bool {
            guard linkPopup.isOpen, let context = linkContext else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): linkPopup.move(1)
            case #selector(NSResponder.moveUp(_:)): linkPopup.move(-1)
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                guard let pick = linkPopup.selection else { return false }
                acceptLink(pick)
            case #selector(NSResponder.cancelOperation(_:)):
                dismissedLinkStart = context.queryRange.location
                closeLinkCompletion(keepDismissal: true)
            default:
                return false
            }
            return true
        }

        /// Replace the link being typed with `suggestion`, as one undoable edit.
        private func acceptLink(_ suggestion: LinkCompletion.Suggestion) {
            guard let textView, let context = linkContext else { return }
            let edit = LinkCompletion.accept(suggestion, in: context)
            closeLinkCompletion()
            // Its own undo step, not merged into the typing around it.
            textView.breakUndoCoalescing()
            textView.insertText(edit.text, replacementRange: edit.range)
            textView.breakUndoCoalescing()
            textView.setSelectedRange(NSRange(location: edit.caret, length: 0))
        }

        // MARK: NSTextLayoutManagerDelegate — code blocks get a slab background.

        public func textLayoutManager(_ textLayoutManager: NSTextLayoutManager,
                                      textLayoutFragmentFor location: NSTextLocation,
                                      in textElement: NSTextElement) -> NSTextLayoutFragment {
            if let tcs = textLayoutManager.textContentManager as? NSTextContentStorage,
               let range = textElement.elementRange {
                let start = tcs.offset(from: tcs.documentRange.location, to: range.location)
                let end = tcs.offset(from: tcs.documentRange.location, to: range.endLocation)
                if let placement = markerLines[start] {
                    let f = MarkerFragment(textElement: textElement, range: textElement.elementRange)
                    f.kind = placement.kind
                    f.markerCharIndex = placement.charIndex
                    return f
                }
                if let region = codeRegion(containing: start) {
                    let fragment = CodeBlockFragment(textElement: textElement, range: textElement.elementRange)
                    fragment.roundsTop = start <= region.lowerBound
                    fragment.roundsBottom = end >= region.upperBound
                    fragment.slabInset = slabInset(forBlockAt: region.lowerBound)
                    // Container width from the view bounds (reliable post-layout;
                    // the TLM's container can report 0 during the delegate call).
                    if let tv = textView {
                        let cw = textLayoutManager.textContainer?.size.width ?? 0
                        fragment.fallbackWidth = cw > 0 ? cw : tv.bounds.width - tv.textContainerInset.width * 2
                    }
                    return fragment
                }
            }
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }

        public func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            linkPreview.close()
            guard !isTakingDiskText else { return }
            parent.text = textView.string
            revealCaret = true
            lastCaretParagraph = (textView.string as NSString).paragraphRange(for: textView.selectedRange())
            // Never while an input method is still composing. refresh() rewrites the
            // storage's attributes across the whole document — marked text included —
            // which pulls the composition out from under the IME: typing Hangul, every
            // jamo gets re-styled mid-composition and the text jumps and flickers.
            // Committing the composition sends another textDidChange, and that one
            // styles the finished text.
            guard !textView.hasMarkedText() else { updateLinkCompletion(); return }
            refresh()
            updateLinkCompletion()
        }

        private var lastCaretParagraph: NSRange?

        public func textViewDidChangeSelection(_ notification: Notification) {
            // Marker reveal only depends on which line the caret is on — moving
            // within a line must not restyle the whole document (it re-laid out
            // everything and flickered).
            guard let textView else { return }
            updateLinkCompletion()
            // Not mid-composition: the selection moves with every jamo, and a
            // restyle would pull the marked text out from under the input method.
            // Committing the composition sends textDidChange, which restyles.
            guard !textView.hasMarkedText() else { return }
            if parent.isLive { parent.onCaretMove?(textView.selectedRange().location) }
            // Reading mode reveals no line, so a caret move changes nothing on screen.
            if parent.isReading { return }
            let paragraph = (textView.string as NSString).paragraphRange(for: textView.selectedRange())
            if paragraph == lastCaretParagraph { return }
            lastCaretParagraph = paragraph
            // Off this callback rather than inside it. refresh() rewrites the text
            // storage's attributes, and mutating the storage while AppKit is still
            // settling the new selection leaves the insertion point erased and never
            // repainted: arrowing up through a note made the caret vanish for good
            // (it stayed gone until some other edit brought it back, while arrowing
            // down happened to survive). One runloop hop later the storage edit lands
            // after AppKit has finished with the caret, and the marker reveal still
            // arrives in the same frame.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.textView?.hasMarkedText() != true, !self.isStyledAsShown else { return }
                self.refresh()
            }
        }
    }
}
