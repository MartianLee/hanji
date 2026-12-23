import Foundation

/// Which lines of a text are still there in another version of it. Lines that
/// occur once in both are matched first and the stretches between them after
/// that, so blank and repeated lines go with their neighbours, and a long note
/// rewritten throughout doesn't take long.
public struct LineDiff {
    /// A text's lines (without their "\n"), and where each starts in UTF-16.
    public struct Lines {
        public let text: NSString
        public let starts: [Int]
        public var count: Int { starts.count }
        public init(_ string: String) {
            // A string of our own: a bridged one is slow to read by the character.
            let units = Array(string.utf16)
            text = units.withUnsafeBufferPointer { NSString(characters: $0.baseAddress ?? UnsafePointer([0]), length: units.count) }
            starts = [0] + units.indices.filter { units[$0] == 10 }.map { $0 + 1 }
        }
        /// UTF-16 range of line `i`, its "\n" left out.
        public func range(_ i: Int) -> Range<Int> { starts[i]..<(i + 1 < count ? starts[i + 1] - 1 : text.length) }
        public func string(_ i: Int) -> String {
            let r = range(i)
            return text.substring(with: NSRange(location: r.lowerBound, length: r.count))
        }
        public var all: [String] { (0..<count).map(string) }
        /// The line `offset` is in.
        public func line(at offset: Int) -> Int {
            var low = 0, high = count - 1
            while low < high {
                let mid = (low + high + 1) / 2
                if starts[mid] <= offset { low = mid } else { high = mid - 1 }
            }
            return low
        }
    }

    public let old: Lines
    public let new: Lines
    /// For each old line, the new line it is now; nil when it's gone.
    public private(set) var matches: [Int?]

    /// Lines of the old text that the new one has other lines for; either can be empty.
    public struct Change: Equatable {
        public let old: Range<Int>
        public let new: Range<Int>
        public init(old: Range<Int>, new: Range<Int>) { self.old = old; self.new = new }
    }

    /// What changed, in order.
    public var changes: [Change] {
        var out: [Change] = [], from = (old: 0, new: 0)
        for (i, match) in matches.enumerated() {
            guard let match else { continue }
            if i > from.old || match > from.new { out.append(Change(old: from.old..<i, new: from.new..<match)) }
            from = (i + 1, match + 1)
        }
        if from.old < old.count || from.new < new.count {
            out.append(Change(old: from.old..<old.count, new: from.new..<new.count))
        }
        return out
    }

    /// The changes as edits of the old text, UTF-16 ranges in order: made last
    /// one first, they give the new text.
    public var edits: [(range: NSRange, text: String)] {
        changes.map { change in
            let lines = change.new.map(new.string)
            if change.old.upperBound < old.count {
                let start = old.starts[change.old.lowerBound]
                return (NSRange(location: start, length: old.starts[change.old.upperBound] - start),
                        lines.map { $0 + "\n" }.joined())
            }
            // To the end, where the last line has no "\n": the one before goes along.
            guard change.old.lowerBound > 0 else {
                return (NSRange(location: 0, length: old.text.length), lines.joined(separator: "\n"))
            }
            let start = change.old.isEmpty ? old.text.length : old.starts[change.old.lowerBound] - 1
            return (NSRange(location: start, length: old.text.length - start), lines.map { "\n" + $0 }.joined())
        }
    }

    /// Where the changes are in the new text, whole lines; empty where lines
    /// are gone.
    public var changedRanges: [Range<Int>] {
        changes.map { change in
            guard change.new.lowerBound < new.count else { return new.text.length..<new.text.length }
            let start = new.starts[change.new.lowerBound]
            return start..<(change.new.isEmpty ? start : new.range(change.new.upperBound - 1).upperBound)
        }
    }

    /// A line of a comparison.
    public enum Row: Equatable {
        case same(String), removed(String), added(String)
        /// Lines that are the same, left out.
        case skipped(Int)
    }

    /// The changes, each with `context` lines around it.
    public func rows(context: Int) -> [Row] {
        var out: [Row] = [], from = 0
        func same(_ lines: Range<Int>, before: Int, after: Int) {
            guard lines.count > before + after + 1 else { out += lines.map { .same(old.string($0)) }; return }
            out += lines.prefix(before).map { .same(old.string($0)) }
            out.append(.skipped(lines.count - before - after))
            out += lines.suffix(after).map { .same(old.string($0)) }
        }
        let changes = changes
        for (i, change) in changes.enumerated() {
            same(from..<change.old.lowerBound, before: i == 0 ? 0 : context, after: context)
            out += change.old.map { .removed(old.string($0)) }
            out += change.new.map { .added(new.string($0)) }
            from = change.old.upperBound
        }
        same(from..<old.count, before: changes.isEmpty ? 0 : context, after: 0)
        return out
    }

    public init(from oldText: String, to newText: String) {
        old = Lines(oldText)
        new = Lines(newText)
        matches = Array(repeating: nil, count: old.count)
        // Lines as numbers: equal lines, equal numbers.
        var ids: [String: Int] = [:]
        func number(_ lines: Lines) -> [Int] {
            (0..<lines.count).map { i in
                let line = lines.string(i)
                if let id = ids[line] { return id }
                ids[line] = ids.count
                return ids.count - 1
            }
        }
        let a = number(old), b = number(new)
        var stretches = [(0..<a.count, 0..<b.count)]
        while let (x, y) = stretches.popLast() {
            var (x, y) = (x, y)
            while let i = x.first, let j = y.first, a[i] == b[j] { matches[i] = j; x.removeFirst(); y.removeFirst() }
            while let i = x.last, let j = y.last, a[i] == b[j] { matches[i] = j; x.removeLast(); y.removeLast() }
            guard !x.isEmpty, !y.isEmpty else { continue }
            let anchors = Self.uniqueInBoth(a, x, b, y)
            if anchors.isEmpty {
                // Only repeated lines, or nothing in common.
                guard x.count * y.count <= 250_000 else { continue }
                let gone = Set(Array(b[y]).difference(from: Array(a[x])).removals.compactMap { change -> Int? in
                    if case .remove(let offset, _, _) = change { offset } else { nil }
                })
                var j = y.lowerBound
                for (k, i) in x.enumerated() where !gone.contains(k) {
                    while b[j] != a[i] { j += 1 }
                    matches[i] = j
                    j += 1
                }
                continue
            }
            var from = (x.lowerBound, y.lowerBound)
            for (i, j) in anchors {
                matches[i] = j
                stretches.append((from.0..<i, from.1..<j))
                from = (i + 1, j + 1)
            }
            stretches.append((from.0..<x.upperBound, from.1..<y.upperBound))
        }
    }

    /// Lines that are once in each stretch: the longest run of them in the same
    /// order in both.
    private static func uniqueInBoth(_ a: [Int], _ x: Range<Int>, _ b: [Int], _ y: Range<Int>) -> [(Int, Int)] {
        func once(_ ids: [Int], _ range: Range<Int>) -> [Int: Int] {
            var at: [Int: Int] = [:]
            for i in range { at[ids[i]] = at[ids[i]] == nil ? i : -1 }
            return at.filter { $0.value >= 0 }
        }
        let inOld = once(a, x), inNew = once(b, y)
        let pairs = inOld.compactMap { id, i in inNew[id].map { (i, $0) } }.sorted { $0.0 < $1.0 }
        // Longest increasing run of the new positions.
        var tails: [Int] = [], before = Array(repeating: -1, count: pairs.count)
        for (k, pair) in pairs.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let mid = (low + high) / 2
                if pairs[tails[mid]].1 < pair.1 { low = mid + 1 } else { high = mid }
            }
            if low > 0 { before[k] = tails[low - 1] }
            if low == tails.count { tails.append(k) } else { tails[low] = k }
        }
        var out: [(Int, Int)] = [], k = tails.last ?? -1
        while k >= 0 { out.append(pairs[k]); k = before[k] }
        return out.reversed()
    }
}
