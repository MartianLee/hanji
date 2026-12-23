import Foundation

/// Builds a context snippet around a position in a body: ±40 UTF-16 units,
/// snapped to composed-character boundaries (surrogate-pair safe), newlines
/// flattened, ellipses added, with highlight ranges for the needles (cap 5).
public enum SnippetWindow {
    public static func make(body: String, around center: NSRange, highlight needles: [String])
        -> (text: String, ranges: [Range<Int>]) {
        let ns = body as NSString
        let start = max(0, center.location - 40)
        let end = min(ns.length, NSMaxRange(center) + 40)
        guard end > start else { return ("", []) }
        let window = ns.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        var snippet = ns.substring(with: window).replacingOccurrences(of: "\n", with: " ")
        if window.location > 0 { snippet = "…" + snippet }
        if NSMaxRange(window) < ns.length { snippet += "…" }

        let ranges = Matches.merged(Matches.ranges(of: needles, in: snippet as NSString)).prefix(5)
        return (snippet, Array(ranges))
    }
}
