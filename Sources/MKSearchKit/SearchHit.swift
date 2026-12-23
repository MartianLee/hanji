import Foundation

/// One global-search result. Snippet is a window around the best place in the
/// body; `matchRanges` are UTF-16 ranges INSIDE the snippet (for highlighting);
/// `firstMatchOffset` is the UTF-16 offset in the full body (caret jump).
public struct SearchHit: Identifiable {
    public let path: String
    public let title: String
    public let snippet: String
    public let matchRanges: [Range<Int>]
    public let firstMatchOffset: Int?
    /// How often what was looked for is in the body.
    public let matchCount: Int
    public var id: String { path }

    /// Build a hit from a stored row and the texts that were looked for.
    static func make(path: String, title: String, body: String, looked: [String]) -> SearchHit {
        let ns = body as NSString
        let matches = Matches.ranges(of: looked, in: ns)
        guard let best = Matches.together(matches, within: 80) else {
            let headRange = ns.length == 0 ? NSRange(location: 0, length: 0)
                : ns.rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: min(80, ns.length)))
            return SearchHit(path: path, title: title, snippet: ns.substring(with: headRange),
                             matchRanges: [], firstMatchOffset: nil, matchCount: 0)
        }
        let (snippet, ranges) = SnippetWindow.make(body: body, around: best, highlight: looked)
        return SearchHit(path: path, title: title, snippet: snippet, matchRanges: ranges,
                         firstMatchOffset: best.location, matchCount: Matches.merged(matches).count)
    }
}

/// The best hits, and how many notes there are in all.
public struct SearchResults {
    public let hits: [SearchHit]
    public let total: Int
    public static let none = SearchResults(hits: [], total: 0)

    public init(hits: [SearchHit], total: Int) {
        self.hits = hits
        self.total = total
    }
}

/// Where several texts are in a body, ignoring case.
enum Matches {
    struct Match { let range: NSRange; let text: Int }

    /// Every match, in the order they come.
    static func ranges(of texts: [String], in body: NSString) -> [Match] {
        var out: [Match] = []
        for (i, text) in texts.enumerated() where !text.isEmpty {
            var from = 0
            while from < body.length {
                let r = body.range(of: text, options: [.caseInsensitive],
                                   range: NSRange(location: from, length: body.length - from))
                guard r.location != NSNotFound, r.length > 0 else { break }
                out.append(Match(range: r, text: i))
                from = NSMaxRange(r)
            }
        }
        return texts.count > 1 ? out.sorted { ($0.range.location, $0.text) < ($1.range.location, $1.text) } : out
    }

    /// The first stretch, up to `length` long, with the most of the texts in it.
    static func together(_ matches: [Match], within length: Int) -> NSRange? {
        guard let first = matches.first else { return nil }
        let all = Set(matches.map(\.text)).count
        var best = first.range, most = 1
        for (i, start) in matches.enumerated() where most < all {
            var seen: Set<Int> = [start.text], end = NSMaxRange(start.range)
            for next in matches[(i + 1)...] {
                guard NSMaxRange(next.range) - start.range.location <= length else { break }
                if seen.insert(next.text).inserted { end = max(end, NSMaxRange(next.range)) }
            }
            if seen.count > most {
                most = seen.count
                best = NSRange(location: start.range.location, length: end - start.range.location)
            }
        }
        return best
    }

    /// The matches as ranges that don't overlap.
    static func merged(_ matches: [Match]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for m in matches {
            let r = m.range.location..<NSMaxRange(m.range)
            if let last = out.last, r.lowerBound < last.upperBound {
                out[out.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                out.append(r)
            }
        }
        return out
    }
}
