import Foundation

/// What was typed in the search field, taken apart. Words are looked for
/// separately and a note has to have them all; `"some words"` are looked for as
/// written; `path:` and `tag:` (or a bare `#tag`) narrow the notes; `-` in front
/// of any of these leaves out the notes that have it.
public struct SearchQuery: Equatable {
    public enum Term: Equatable {
        case text(String)
        /// Part of the note's path in the vault, folders and file name.
        case path(String)
        /// A tag's name, lowercased, no `#`. Tags nested under it count.
        case tag(String)
    }
    public private(set) var include: [Term] = []
    public private(set) var exclude: [Term] = []
    /// Two or more words as they were typed in a row: notes that have them like
    /// that come first.
    public private(set) var phrase: String?

    public var isEmpty: Bool { include.isEmpty && exclude.isEmpty }

    public init(_ typed: String) {
        self.init()
        let chars = Array(typed.precomposedStringWithCanonicalMapping)
        let quotes: Set<Character> = ["\"", "\u{201C}", "\u{201D}"]   // “ ” are what macOS may type
        var i = 0
        /// The quoted words at `i` (to the end while the quote isn't closed), or nil.
        func quoted() -> String? {
            guard i < chars.count, quotes.contains(chars[i]) else { return nil }
            let end = chars[(i + 1)...].firstIndex(where: quotes.contains) ?? chars.count
            defer { i = min(end + 1, chars.count) }
            return String(chars[(i + 1)..<end])
        }
        func word() -> String {
            let end = chars[i...].firstIndex(where: \.isWhitespace) ?? chars.count
            defer { i = end }
            return String(chars[i..<end])
        }
        /// Whether `name` (an operator, colon included) is at `i`; steps past it.
        func take(_ name: String) -> Bool {
            guard chars[i...].prefix(name.count).map({ $0.lowercased() }).joined() == name else { return false }
            i += name.count
            return true
        }
        var row: [String] = []
        while i < chars.count {
            if chars[i].isWhitespace { i += 1; continue }
            var leavesOut = false
            if chars[i] == "-" {
                // Only right before something to look for: "->" and "--flag" are text.
                let next = i + 1 < chars.count ? chars[i + 1] : " "
                if next.isWhitespace { row.append("-"); i += 1; continue }
                if next.isLetter || next.isNumber || next == "#" || quotes.contains(next) { leavesOut = true; i += 1 }
            }
            let term: Term
            if take("path:") {
                term = .path(quoted() ?? word())
            } else if take("tag:") {
                term = .tag(Self.tagName(quoted() ?? word()))
            } else if let words = quoted() {
                term = .text(words.trimmingCharacters(in: .whitespacesAndNewlines))
            } else {
                let word = word()
                term = Self.wholeTag(word).map { .tag(Self.tagName($0)) } ?? .text(word)
            }
            switch term {
            case .text(let s), .path(let s), .tag(let s): if s.isEmpty { continue }   // still being typed
            }
            if leavesOut { exclude.append(term); continue }
            include.append(term)
            if case .text(let words) = term { row.append(words) }
        }
        if texts.count > 1 { phrase = row.joined(separator: " ") }
    }

    /// The text a note has to have.
    public var texts: [String] {
        include.compactMap { if case .text(let words) = $0 { words } else { nil } }
    }

    /// `text` as it is, nothing in it an operator: what replacing works on.
    public static func literal(_ text: String) -> SearchQuery {
        var query = SearchQuery()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        if !text.isEmpty { query.include = [.text(text)] }
        return query
    }

    private static func tagName(_ typed: String) -> String {
        typed.trimmingCharacters(in: CharacterSet(charactersIn: "#/")).lowercased()
    }

    /// The tag's name when `word` is one `#tag` and nothing else.
    private static func wholeTag(_ word: String) -> String? {
        let tags = Tags.occurrences(in: word)
        guard tags.count == 1, tags[0].range == 0..<(word as NSString).length else { return nil }
        return tags[0].name
    }

    private init() {}
}
