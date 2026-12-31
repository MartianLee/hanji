import AppKit
import MarkdownCore

/// Applies a DecorationSet to an NSTextStorage. The marker-hiding technique
/// (M1 spike, R1) collapses marker glyphs with a near-zero font + clear color.
public enum LivePreviewStyler {
    /// User-adjustable editor font size (Settings ▸ Appearance ▸ Font size,
    /// Obsidian-style). Every text role scales from this.
    public static var baseFontSize: CGFloat = 16
    /// Text and code fonts (Settings ▸ Appearance), as `EditorFonts` choices.
    public static var textFont = ""
    public static var codeFont = ""
    public static var baseFont: NSFont { EditorFonts.text(textFont, size: baseFontSize) }
    static func codeFont(ofSize size: CGFloat) -> NSFont { EditorFonts.code(codeFont, size: size) }

    /// Hanging indent for an ordered item, measured rather than hard-coded so a
    /// wrapped line still lines up under the text at whatever font size the user
    /// picked. `10. ` is the widest marker a list normally reaches.
    static var orderedIndent: CGFloat {
        ("10. " as NSString).size(withAttributes: [.font: baseFont]).width.rounded()
    }

    /// Reading rhythm shared by all paragraph styles (body, lists, quotes, …):
    /// a roomier line height plus a visible gap between paragraphs, instead of
    /// AppKit's tight single-spaced default.
    /// What a fresh line is typed with — the body style `apply` gives plain text.
    /// NSTextView lays out a new empty line (and the extra line at the end of the
    /// note) with its typing attributes; without the body paragraph style that
    /// line is shorter (×1.0, no spacing) until its first character is restyled,
    /// so AppKit's scroll-to-caret went down on Return and back up on the next key.
    public static var typingAttributes: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: EditorPalette.ink, .paragraphStyle: bodyParagraph()]
    }

    /// Body line height (Settings ▸ Appearance ▸ Line height).
    public static var lineHeightMultiple: CGFloat = 1.6

    static func bodyParagraph() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = lineHeightMultiple
        p.paragraphSpacing = 3
        return p
    }

    /// Copy `styled`'s attributes into `storage`, touching only the runs that
    /// differ. TextKit 2 discards the layout of every range whose attributes are
    /// set — even to the values they already had — and falls back to estimated
    /// line heights there. Restyling the whole document on each keystroke did
    /// exactly that, so AppKit scrolled to the caret's *estimated* position and the
    /// real layout then landed it thousands of points off screen. Style into a
    /// copy, then commit the difference.
    /// `styled` may be one stretch of the document starting at `offset` (a
    /// paragraph-aligned slice restyled on its own); only that stretch is compared.
    public static func commit(_ styled: NSAttributedString, to storage: NSTextStorage, at offset: Int = 0) {
        guard offset >= 0, offset + styled.length <= storage.length else { return }
        var changes: [(range: NSRange, attrs: [NSAttributedString.Key: Any])] = []
        styled.enumerateAttributes(in: NSRange(location: 0, length: styled.length), options: []) { attrs, local, _ in
            let range = NSRange(location: local.location + offset, length: local.length)
            var same = NSRange()
            let current = storage.attributes(at: range.location, longestEffectiveRange: &same, in: range)
            if same == range && NSDictionary(dictionary: current).isEqual(to: attrs) { return }
            changes.append((range, attrs))
        }
        guard !changes.isEmpty else { return }
        storage.beginEditing()
        for change in changes { storage.setAttributes(change.attrs, range: change.range) }
        storage.endEditing()
    }

    public static func apply(_ deco: DecorationSet, to storage: NSTextStorage) {
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes([.font: baseFont, .foregroundColor: EditorPalette.ink,
                               .paragraphStyle: bodyParagraph()], range: full)
        // Phase 1: absolute styles (fonts/colors/paragraphs). Trait styles wait
        // so they can compose with whatever font phase 1 set (bold inside a
        // heading keeps the heading size).
        let orderedText = orderedIndent
        for run in deco.styles where !isTraitStyle(run.style) {
            let r = clamp(run.range, length: storage.length)
            // Before the empty-run check: an item with nothing typed yet puts the caret there too.
            if case .orderedItem = run.style { alignOrderedText(at: r.location, to: orderedText, in: storage) }
            guard r.length > 0 else { continue }
            var attrs = attributes(for: run.style)
            // Paragraph styles must cover whole paragraphs to survive attribute
            // fixing, so expand them to the run's paragraph range; other attributes
            // stay on the text range.
            if let pstyle = attrs[.paragraphStyle] {
                attrs[.paragraphStyle] = nil
                let para = (storage.string as NSString).paragraphRange(for: r)
                storage.addAttributes([.paragraphStyle: pstyle], range: para)
            }
            if !attrs.isEmpty { storage.addAttributes(attrs, range: r) }
        }
        // Phase 2: trait styles (bold/italic/inline code) derived from the
        // current font at each position.
        for run in deco.styles where isTraitStyle(run.style) {
            let r = clamp(run.range, length: storage.length)
            guard r.length > 0 else { continue }
            applyTrait(run.style, in: r, to: storage)
        }
        for hiddenRange in deco.hidden {
            let r = clamp(hiddenRange, length: storage.length)
            if r.length > 0 {
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 0.01),
                                       .foregroundColor: NSColor.clear], range: r)
            }
        }
        storage.endEditing()
    }

    /// An ordered item's text starts at the same place whatever its number —
    /// `1.`, `4.` and `10.` alike, and where its wrapped lines start
    /// (`orderedIndent`): the number's `.` / `)` is spaced out by the width a
    /// narrower number leaves. (On the delimiter, not the space after it: kern
    /// on the space would leave the caret at the start of the text floating in
    /// the gap.) A number wider than that (`100.`) just pushes on.
    static func alignOrderedText(at textStart: Int, to target: CGFloat, in storage: NSTextStorage) {
        let ns = storage.string as NSString
        guard textStart >= 3, textStart <= ns.length, ns.character(at: textStart - 1) == 0x20,
              ns.character(at: textStart - 2) == 0x2E || ns.character(at: textStart - 2) == 0x29 else { return }
        var markerStart = ns.lineRange(for: NSRange(location: textStart - 1, length: 0)).location
        while markerStart < textStart, ns.character(at: markerStart) == 0x20 || ns.character(at: markerStart) == 0x09 {
            markerStart += 1
        }
        let marker = ns.substring(with: NSRange(location: markerStart, length: textStart - markerStart))
        let room = target - (marker as NSString).size(withAttributes: [.font: baseFont]).width
        guard room > 0.25 else { return }
        storage.addAttribute(.kern, value: room, range: NSRange(location: textStart - 2, length: 1))
    }

    static func isTraitStyle(_ style: SpanStyle) -> Bool {
        switch style {
        case .bold, .italic, .inlineCode, .math: return true
        default: return false
        }
    }

    /// Compose a trait style with the font already present (heading-size bold,
    /// heading-size inline code, …).
    static func applyTrait(_ style: SpanStyle, in range: NSRange, to storage: NSTextStorage) {
        storage.enumerateAttribute(.font, in: range, options: []) { value, sub, _ in
            let current = (value as? NSFont) ?? baseFont
            switch style {
            case .bold:
                storage.addAttribute(.font, value: NSFontManager.shared.convert(current, toHaveTrait: .boldFontMask), range: sub)
            case .italic:
                storage.addAttribute(.font, value: NSFontManager.shared.convert(current, toHaveTrait: .italicFontMask), range: sub)
            case .inlineCode:
                let size = max(4, current.pointSize - 1)
                storage.addAttributes([.font: codeFont(ofSize: size),
                                       .backgroundColor: EditorPalette.code], range: sub)
            case .math:
                storage.addAttributes([.font: mathFont(ofSize: current.pointSize), .foregroundColor: mathColor], range: sub)
            default:
                break
            }
        }
    }

    static func attributes(for style: SpanStyle) -> [NSAttributedString.Key: Any] {
        switch style {
        case .heading(let level):
            // Heading sizes as multiples of the base, so the user's font-size
            // setting scales the whole hierarchy.
            let ratios: [Int: CGFloat] = [1: 1.625, 2: 1.375, 3: 1.1875, 4: 1.125, 5: 1.0625, 6: 1.0]
            let size = (baseFontSize * (ratios[level] ?? 1.0)).rounded()
            // Headings get breathing room above (more for higher levels).
            let p = bodyParagraph()
            p.lineHeightMultiple = 1.2
            p.paragraphSpacingBefore = [1: 10, 2: 8, 3: 6][level] ?? 4
            return [.font: textFont.isEmpty ? NSFont.systemFont(ofSize: size, weight: .semibold) : EditorFonts.boldText(textFont, size: size),
                    .paragraphStyle: p]
        case .bold:
            return [.font: NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)]
        case .italic:
            return [.font: NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)]
        case .inlineCode:
            return [.font: codeFont(ofSize: baseFontSize - 1),
                    .backgroundColor: EditorPalette.code]
        case .link:
            return [.foregroundColor: EditorPalette.accent,
                    .underlineStyle: NSUnderlineStyle.single.rawValue]
        case .tag:
            // A pill: accent text on a faint accent wash.
            return [.foregroundColor: EditorPalette.accent,
                    .backgroundColor: EditorPalette.accent.withAlphaComponent(0.14)]
        case .blockquote:
            let p = bodyParagraph()
            p.firstLineHeadIndent = 16
            p.headIndent = 16
            return [.foregroundColor: EditorPalette.secondary, .paragraphStyle: p]
        case .frontmatter:
            return [.font: codeFont(ofSize: baseFontSize - 3),
                    .foregroundColor: NSColor.tertiaryLabelColor]
        case .listItem:
            let p = bodyParagraph()
            p.headIndent = 20
            p.paragraphSpacing = 2     // list items sit closer than paragraphs
            return [.paragraphStyle: p]
        case .orderedItem:
            let p = bodyParagraph()
            p.headIndent = orderedIndent
            p.paragraphSpacing = 2
            return [.paragraphStyle: p]
        case .task(let done):
            let p = bodyParagraph()
            p.headIndent = 20
            p.paragraphSpacing = 2
            if done {
                return [.paragraphStyle: p,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .foregroundColor: EditorPalette.secondary]
            }
            return [.paragraphStyle: p]
        case .codeBlock:
            let p = bodyParagraph()
            p.lineHeightMultiple = 1.2   // code reads better a touch tighter
            p.paragraphSpacing = 0
            // Keep wrapped code aligned with its first line inside the slab.
            p.firstLineHeadIndent = 16
            p.headIndent = 16
            p.tailIndent = -16
            return [.font: codeFont(ofSize: baseFontSize - 2),
                    .paragraphStyle: p]
        case .callout:
            let p = bodyParagraph()
            p.firstLineHeadIndent = 16
            p.headIndent = 16
            return [.backgroundColor: NSColor.systemBlue.withAlphaComponent(0.12),
                    .paragraphStyle: p]
        case .strikethrough:
            return [.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: EditorPalette.secondary]
        case .highlight:
            return [.backgroundColor: highlightColor]
        case .math:
            return [.font: mathFont(ofSize: baseFontSize), .foregroundColor: mathColor]
        case .footnoteRef:
            // Raised and small, like a printed footnote mark.
            return [.font: EditorFonts.text(textFont, size: (baseFontSize * 0.72).rounded()),
                    .baselineOffset: (baseFontSize * 0.35).rounded(),
                    .foregroundColor: EditorPalette.accent]
        case .footnoteDef:
            return [.foregroundColor: EditorPalette.secondary]
        }
    }

    /// Inline math is set, not rendered: STIX (shipped with macOS) italic.
    static func mathFont(ofSize size: CGFloat) -> NSFont {
        NSFont(name: "STIXGeneral-Italic", size: size)
            ?? NSFontManager.shared.convert(EditorFonts.text(textFont, size: size), toHaveTrait: .italicFontMask)
    }
    static let mathColor = NSColor.systemIndigo

    /// `==highlight==`: a marker-pen yellow, fainter on a dark background.
    static let highlightColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor.systemYellow.withAlphaComponent(dark ? 0.3 : 0.45)
    }

    static func clamp(_ r: Range<Int>, length: Int) -> NSRange {
        let lo = max(0, min(r.lowerBound, length))
        let hi = max(lo, min(r.upperBound, length))
        return NSRange(location: lo, length: hi - lo)
    }

    /// Syntax highlighting follows the paper and ink palette.
    static func codeColor(_ kind: CodeHighlighter.TokenKind) -> NSColor {
        switch kind {
        case .keyword: return EditorPalette.keyword
        case .type:    return EditorPalette.typeName
        case .string:  return EditorPalette.string
        case .number:  return EditorPalette.number
        case .comment: return EditorPalette.secondary
        }
    }

    /// Add foreground colors to syntax tokens inside each code block's body.
    /// Runs after `apply` (which resets colors), leaving the mono font + slab
    /// background untouched. `regions` come from `CodeBlockParser.regions`.
    public static func highlightCode(_ regions: [CodeBlockRegion], in storage: NSTextStorage) {
        let ns = storage.string as NSString
        storage.beginEditing()
        for region in regions where region.body.upperBound > region.body.lowerBound {
            let loc = region.body.lowerBound
            let len = region.body.upperBound - region.body.lowerBound
            guard loc >= 0, loc + len <= ns.length else { continue }
            let body = ns.substring(with: NSRange(location: loc, length: len))
            for token in CodeHighlighter.tokens(in: body, language: region.language) {
                let r = NSRange(location: loc + token.range.lowerBound,
                                length: token.range.upperBound - token.range.lowerBound)
                guard r.location >= 0, r.location + r.length <= ns.length else { continue }
                storage.addAttribute(.foregroundColor, value: codeColor(token.kind), range: r)
            }
        }
        storage.endEditing()
    }
}
