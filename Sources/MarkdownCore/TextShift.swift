import Foundation

/// Where a place in a text is after the text was changed somewhere else — by
/// another app, say: with its line, or where that line was if it's gone.
/// Offsets are UTF-16.
public struct TextShift {
    public let diff: LineDiff

    public init(from old: String, to new: String) { diff = LineDiff(from: old, to: new) }

    public func new(_ offset: Int) -> Int {
        guard offset > 0 else { return 0 }                  // the start of the text stays that
        let (old, new) = (diff.old, diff.new)
        let offset = min(offset, old.text.length)
        let line = old.line(at: offset)
        let column = offset - old.starts[line]
        if let same = diff.matches[line] { return new.starts[same] + column }
        // Changed: the new lines in its place, as far into them as it was.
        let above = diff.matches[..<line].lastIndex { $0 != nil }
        let below = diff.matches[line...].first { $0 != nil } ?? nil
        let first = above.map { diff.matches[$0]! + 1 } ?? 0
        let place = first + line - (above.map { $0 + 1 } ?? 0)
        guard place < below ?? new.count else {
            return below.map { new.starts[$0] } ?? new.text.length
        }
        return new.starts[place] + self.column(column, of: old.string(line), in: new.string(place))
    }

    /// `column` of a line in an edited version of it: around what was replaced.
    private func column(_ column: Int, of old: String, in new: String) -> Int {
        let (a, b) = (Array(old.utf16), Array(new.utf16))
        let start = zip(a, b).prefix { $0 == $1 }.count
        guard column > start else { return column }
        let end = zip(a.reversed(), b.reversed()).prefix(min(a.count, b.count) - start).prefix { $0 == $1 }.count
        let moved = column >= a.count - end ? column + b.count - a.count : min(column, b.count - end)
        guard moved < b.count else { return b.count }
        return (new as NSString).rangeOfComposedCharacterSequence(at: moved).location
    }
}
