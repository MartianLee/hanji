import Foundation
import MarkdownCore

/// A place in a note stays with its line when the note is changed around it.
func textShiftChecks() {
    /// `|` marks the place in both texts.
    func check(_ old: String, _ new: String, _ why: String) {
        func split(_ s: String) -> (String, Int) {
            let at = (s as NSString).range(of: "|").location
            return ((s as NSString).replacingCharacters(in: NSRange(location: at, length: 1), with: ""), at)
        }
        let (a, from) = split(old), (b, to) = split(new)
        expectEqual(TextShift(from: a, to: b).new(from), to, why)
    }
    check("one\ntw|o\nthree\n", "one\ntw|o\nthree\nfour\n", "added below")
    check("one\ntw|o\nthree\n", "zero\none\ntw|o\nthree\n", "added above")
    check("one\ntwo\nth|ree\nfour\nfive\n", "ONE!\ntwo\nth|ree\nfour\nmore\nfive\n", "changed above and below")
    check("a\n\nb\n\nmid|dle\n\nc\n\nd\n", "a2\n\nnew\n\nb\n\nmid|dle\n\nc\n\nd2\n", "among blank lines")
    check("a\nx\n|\ny\nb\n", "A\nq\nx\n|\ny\nB\n", "on a blank line between lines that stayed")
    check("top\nkeep\nthis li|ne\nend\n", "TOP\nkeep\nthat li|ne\nEND\n", "in a line that was changed itself")
    check("one\ntwo\ngone| line\nthree\n", "one\ntwo\n|three\n", "in a line that was removed")
    check("one\ntwo|", "one\ntwo|\nthree", "at the end, added to")
    check("|one\n", "|zero\none\n", "at the very start")
    check("가나\n다|라\n", "새 줄 👍\n가나\n다|라\n", "Korean and emoji")
    check("A paragraph. It has a mid|dle.\n", "A much longer paragraph. It has a mid|dle.\n", "in a paragraph changed before it")
    func changes(_ a: String, _ b: String) -> [LineDiff.Change] { LineDiff(from: a, to: b).changes }
    expectEqual(changes("a\nb\nc", "a\nb\nc"), [], "no change")
    expectEqual(changes("a\nb\nc", "a\nX\nY\nc\nd"), [.init(old: 1..<2, new: 1..<3), .init(old: 3..<3, new: 4..<5)], "replaced and added")
    expectEqual(changes("a\n\nb\n\nc", "a\n\nc"), [.init(old: 2..<4, new: 2..<2)], "removed among blank lines")
    expectEqual(changes("x\nx\ny\nx", "x\ny\nx\nx"), [.init(old: 1..<2, new: 1..<1), .init(old: 3..<3, new: 2..<3)], "repeated lines")
    // Whatever changed, putting the changes in gives the new text.
    var seed: UInt64 = 11
    func pick(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
    for _ in 0..<300 {
        let a = (0..<pick(14)).map { _ in ["", "a", "b", "c", "d", "e\(pick(9))"][pick(6)] }
        var b = a
        for _ in 0..<pick(5) { let at = pick(b.count + 1); if pick(2) == 0 || at == b.count { b.insert("n\(pick(5))", at: at) } else { b.remove(at: at) } }
        let d = LineDiff(from: a.joined(separator: "\n"), to: b.joined(separator: "\n"))
        var built = (0..<d.old.count).map(d.old.string)
        for c in d.changes.reversed() { built.replaceSubrange(c.old, with: c.new.map(d.new.string)) }
        let edited = NSMutableString(string: a.joined(separator: "\n"))
        for e in d.edits.reversed() { edited.replaceCharacters(in: e.range, with: e.text) }
        guard edited.isEqual(to: b.joined(separator: "\n")) else { expectEqual(edited as String, b.joined(separator: "\n"), "edits give the text: \(a)"); break }
        guard built.joined(separator: "\n") == b.joined(separator: "\n") else { expectEqual(built, b, "changes rebuild the text: \(a)"); break }
    }
    expectEqual(TextShift(from: "abc", to: "").new(3), 0, "emptied")
    expectEqual(TextShift(from: "", to: "abc").new(0), 0, "from nothing")
    expectEqual(TextShift(from: "a\nb\nc", to: "x👍").new(2) == 2, false, "never inside a character")
    for offset in 0...6 {
        let to = TextShift(from: "qq\nww\n", to: "👨‍👩‍👧 zz").new(offset)
        expect(to == 0 || to >= 8, "nothing in common: whole characters only (\(offset) → \(to))")
    }
    let long = (0..<20_000).map { "line \($0)" }.joined(separator: "\n"), other = (0..<20_000).map { "other \($0)" }.joined(separator: "\n")
    let start = Date()
    _ = TextShift(from: long, to: other).new(100_000)
    let took = Date().timeIntervalSince(start)
    expect(took < 1, "a long note rewritten throughout is quick (\(took) s)")
}
