import Foundation
import MarkdownCore
import MKSearchKit

/// How a typed query is taken apart.
func searchQueryParseChecks() {
    func check(_ typed: String, _ include: [SearchQuery.Term], without exclude: [SearchQuery.Term] = [], _ why: String) {
        let q = SearchQuery(typed)
        expectEqual(q.include, include, "\(why): \(typed)")
        expectEqual(q.exclude, exclude, "\(why), left out: \(typed)")
    }
    check("프로젝트  예산안", [.text("프로젝트"), .text("예산안")], "words are separate")
    check("\"project plan\" draft", [.text("project plan"), .text("draft")], "quotes keep words together")
    check("“project plan”", [.text("project plan")], "smart quotes too")
    check("\"project pl", [.text("project pl")], "a quote still being typed")
    check("budget -draft -\"old plan\"", [.text("budget")], without: [.text("draft"), .text("old plan")], "a minus leaves out")
    check("path:Projects/ plan", [.path("Projects/"), .text("plan")], "path:")
    check("path:\"My Notes\" -path:Archive", [.path("My Notes")], without: [.path("Archive")], "a quoted path")
    check("tag:Work tag:#Home/ #회의 -#draft", [.tag("work"), .tag("home"), .tag("회의")], without: [.tag("draft")], "tags")
    check("Tag:work PATH:a", [.tag("work"), .path("a")], "operators in any case")
    check("회의 path: tag: tag:# -", [.text("회의")], "an operator with nothing after it yet")
    check("https://a.b 12:30 foo:bar", [.text("https://a.b"), .text("12:30"), .text("foo:bar")], "other colons are text")
    check("--changed -> 2026-12-24 a-b", [.text("--changed"), .text("->"), .text("2026-12-24"), .text("a-b")], "other dashes are text")
    check("\"#work\" \"path:x\" C# #1", [.text("#work"), .text("path:x"), .text("C#"), .text("#1")], "quoted, or not a tag")
    check("회의".decomposedStringWithCanonicalMapping, [.text("회의")], "stored text is precomposed")
    for blank in ["", "  ", "-", "\"\"", "path:"] { expect(SearchQuery(blank).isEmpty, "nothing to look for: [\(blank)]") }

    expectEqual(SearchQuery("first step").phrase, "first step", "words in a row")
    expectEqual(SearchQuery("a - b").phrase, "a - b", "as typed")
    expectEqual(SearchQuery("first step tag:x -y").phrase, "first step", "operators aside")
    expectEqual(SearchQuery("first tag:x").phrase, nil, "one word is no phrase")
    expectEqual(SearchQuery.literal(" path:x -y ").include, [.text("path:x -y")], "literal: no operators")
    expect(SearchQuery.literal(" ").isEmpty, "literal: blank")
}

/// Words, phrases, exclusions, `path:` and `tag:` against an index.
func searchOperatorChecks() {
    let fm = FileManager.default
    let vault = fm.temporaryDirectory.appendingPathComponent("mk-ops-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: SearchIndex.indexFileURL(forVault: vault)); try? fm.removeItem(at: vault) }
    let far = String(repeating: "가나다라 ", count: 60)
    let notes = [
        "Projects/plan.md": "프로젝트 일정과 예산안 검토 #work/hanji",
        "Projects/exact.md": "\(far)이번 프로젝트 예산안 확정",
        "Archive/old.md": "예산안 초안, 프로젝트 종료 #work",
        "Archive/회의록.md": "내년 예산 이야기. 다음 회의 때 다시",
        "Notes/회의 예산.md": "제목에만 있다",
        "Notes/apart.md": "alpha here \(far) beta there \(far) alpha beta",
        "Notes/repeat.md": "needle Needle NEEDLE",
        "한글 폴더".decomposedStringWithCanonicalMapping + "/n.md": "무엇",
        "Notes/100%.md": "50% off_season",
    ]
    for (path, body) in notes {
        let url = vault.appendingPathComponent(path)
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? body.write(to: url, atomically: true, encoding: .utf8)
    }
    guard let index = try? SearchIndex(vaultRoot: vault), (try? index.reindexAll(vault: vault)) != nil else {
        expect(false, "index opens"); return
    }
    func found(_ q: String) -> [String] {
        do { return try index.results(for: SearchQuery(q)).hits.map { $0.title } } catch { return ["error: \(error)"] }
    }
    func check(_ q: String, _ titles: Set<String>, _ why: String) { expectEqual(Set(found(q)), titles, "\(why): \(q)") }

    check("프로젝트 예산안", ["plan", "exact", "old"], "all the words, anywhere, in any order")
    expectEqual(found("프로젝트 예산안").first, "exact", "the words as typed come first")
    check("\"프로젝트 예산안\"", ["exact"], "quoted: only as written")
    check("회의 예산", ["회의록", "회의 예산"], "two-letter words, in the text or the title")
    expectEqual(found("회의 예산").first, "회의 예산", "as typed first, a title included")
    check("프로젝트 예산", ["plan", "exact", "old"], "long and short words together")
    check("프로젝트 -초안", ["plan", "exact"], "leaving out a short word")
    check("프로젝트 -\"프로젝트 예산안\"", ["plan", "old"], "leaving out a phrase")
    check("tag:work", ["plan", "old"], "a tag, nested ones included")
    check("#work/hanji", ["plan"], "a nested tag")
    check("#work 초안", ["old"], "a tag and a word")
    check("예산안 -tag:work", ["exact"], "leaving out a tag")
    check("path:projects", ["plan", "exact"], "a folder, in any case")
    check("path:Archive/ 예산안", ["old"], "a folder and a word")
    check("프로젝트 -path:archive", ["plan", "exact"], "leaving out a folder")
    check("path:\"한글 폴더\"", ["n"], "a folder stored decomposed")
    check("path:0%", ["100%"], "no wildcards in a path")
    check("0% f_s", ["100%"], "nor in short words")
    check("-프로젝트 -path:Notes", ["회의록", "n"], "only leaving out")
    check("zzzz 프로젝트", [], "one word missing, no result")
    check("프로젝트 AND 초안", [], "FTS5's own words are just words")
    check("\"프로젝트*\"", [], "and its symbols")

    let apart = try? index.results(for: SearchQuery("alpha beta")).hits.first { $0.title == "apart" }
    let body = notes["Notes/apart.md"]! as NSString
    expectEqual(apart?.firstMatchOffset, body.range(of: "alpha beta").location, "it opens where the words are together")
    expectEqual(apart?.matchRanges.count, 2, "both words are marked")
    expectEqual(apart?.matchCount, 4, "and all of them counted")
    let repeated = (try? index.results(for: SearchQuery("needle needles -x")).hits.count) ?? -1
    expectEqual(repeated, 0, "needles isn't there")
    let one = try? index.results(for: SearchQuery("needle need")).hits.first
    expectEqual(one?.matchCount, 3, "a word inside another counts once")
    expectEqual(one?.matchRanges, [0..<6, 7..<13, 14..<20], "and is marked once")

    let cut = try? index.results(for: SearchQuery("프로젝트"), limit: 2)
    expectEqual(cut?.hits.count, 2, "at most the limit")
    expectEqual(cut?.total, 3, "with how many there are")
    expectEqual((try? index.results(for: .literal("tag:work")))?.total, 0, "literal: an operator is text")
    expectEqual((try? index.results(for: .literal("프로젝트 예산안")))?.hits.map(\.title), ["exact"], "literal: as written")
}
