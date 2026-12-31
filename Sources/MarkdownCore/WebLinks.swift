import Foundation

/// A `[text](https://…)` link: the address it opens, and the whole token's
/// range in UTF-16.
public struct WebLink: Equatable {
    public let url: URL
    public let range: Range<Int>
}

/// The links in a note that lead out of the vault, to a web page or a mail
/// address. `LinkParser` has the ones that lead to notes.
public enum WebLinks {
    /// What a note may open. Any other scheme (`file:`, an app's own) could make
    /// a click on someone else's note do more than show a page.
    private static let schemes = ["https://", "http://", "mailto:"].map { Array($0.utf16) }
    /// Longer than any real address; bounds the scan of a line of broken links.
    private static let maxLength = 8_192

    /// In document order, skipping images, code and frontmatter.
    public static func links(in text: String) -> [WebLink] {
        guard text.contains("](") else { return [] }
        let s = Array(text.utf16)
        var out: [WebLink] = []
        var lastClose = -1            // the previous `]` on this line: link text can't hold one
        var lineStart = 0
        var i = 0
        while i < s.count {
            if s[i] == newline { lineStart = i + 1; lastClose = -1; i += 1; continue }
            guard s[i] == closeBracket else { i += 1; continue }
            let from = max(lineStart, lastClose + 1)
            lastClose = i
            guard i + 1 < s.count, s[i + 1] == openParen, isWebAddress(s, at: i + 2),
                  let open = s[from..<i].firstIndex(of: openBracket), open + 1 < i,
                  open == 0 || s[open - 1] != bang,
                  let dest = destination(s, from: i + 2),
                  let url = URL(string: String(decoding: s[(i + 2)..<dest.end], as: UTF16.self),
                                encodingInvalidCharacters: true)
            else { i += 1; continue }
            out.append(WebLink(url: url, range: open..<dest.close + 1))
            i = dest.close + 1
        }
        guard !out.isEmpty else { return [] }
        let skipped = [Frontmatter.range(in: text)].compactMap { $0 } + CodeBlockParser.allCodeRanges(in: text)
        return out.filter { link in !skipped.contains { $0.overlaps(link.range) } }
    }

    private static func isWebAddress(_ s: [UInt16], at start: Int) -> Bool {
        schemes.contains { scheme in
            guard start + scheme.count < s.count else { return false }
            for (expected, unit) in zip(scheme, s[start...]) {
                let lower: UInt16 = unit >= 65 && unit <= 90 ? unit + 32 : unit
                if lower != expected { return false }
            }
            return true
        }
    }

    /// Where the address from `start` ends, and the `)` that closes the link. The
    /// address may hold balanced parentheses (`…/Paper_(bag)`), and a quoted
    /// title may follow it.
    private static func destination(_ s: [UInt16], from start: Int) -> (end: Int, close: Int)? {
        var depth = 0
        var firstClose: Int?
        var j = start
        let limit = min(s.count, start + maxLength)
        while j < limit, s[j] != newline {
            switch s[j] {
            case openParen: depth += 1
            case closeParen:
                if depth == 0 { return (j, j) }
                if firstClose == nil { firstClose = j }
                depth -= 1
            case space, tab: return title(s, after: j, limit: limit).map { (j, $0) }
            default: break
            }
            j += 1
        }
        return firstClose.map { ($0, $0) }     // never balanced: up to the first `)`
    }

    /// The `)` after an optional `"title"`.
    private static func title(_ s: [UInt16], after end: Int, limit: Int) -> Int? {
        var j = end
        func skipSpaces() { while j < limit, s[j] == space || s[j] == tab { j += 1 } }
        skipSpaces()
        if j < limit, s[j] == quote {
            j += 1
            while j < limit, s[j] != quote, s[j] != newline { j += 1 }
            guard j < limit, s[j] == quote else { return nil }
            j += 1
            skipSpaces()
        }
        return j < limit && s[j] == closeParen ? j : nil
    }

    private static let newline = UInt16(10), tab = UInt16(9), space = UInt16(32), bang = UInt16(33), quote = UInt16(34)
    private static let openParen = UInt16(40), closeParen = UInt16(41), openBracket = UInt16(91), closeBracket = UInt16(93)
}
