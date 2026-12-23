import Foundation
import MarkdownCore
import MKSearchKit
import VaultKit

/// What the command-line tool and the MCP server can find out about a vault.
/// Everything here reads: changing a note is left to the tools an agent already
/// has for files, and Hanji keeps versions of what they do.
public final class VaultReader {
    public struct Failure: Error, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    public let root: URL
    private let vault: Vault
    private let index: SearchIndex

    /// `indexFile` is this tool's own: the app learns what changed in a vault
    /// from its index, and mustn't find a change already in there.
    public init(root: URL, indexFile: URL? = nil) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw Failure("There's no folder at \(root.path).")
        }
        self.root = root.standardizedFileURL
        vault = Vault(root: self.root)
        let shared = SearchIndex.indexFileURL(forVault: self.root)
        index = try SearchIndex(file: indexFile ?? shared.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("index-tools").appendingPathComponent(shared.lastPathComponent))
    }

    public struct Hit { public let path: String, line: Int?, matches: Int, snippet: String }

    public func search(_ query: String, limit: Int) throws -> (hits: [Hit], total: Int) {
        try index.reindexAll(vault: root)
        let found = try index.results(for: SearchQuery(query), limit: limit)
        return (try found.hits.map { hit in
            let line = try hit.firstMatchOffset.flatMap { offset in try index.body(of: hit.path).map { LineDiff.Lines($0).line(at: offset) + 1 } }
            return Hit(path: hit.path, line: line, matches: hit.matchCount, snippet: hit.snippet)
        }, found.total)
    }

    /// The note `name` means — a vault-relative path, or a name as in `[[…]]`.
    /// Only ever one the vault lists, so no path leads out of it.
    public func path(of name: String) throws -> String {
        let paths = try list(in: nil)
        guard let path = paths.first(where: { $0 == name }) ?? LinkTarget.resolve(name.precomposedStringWithCanonicalMapping, in: paths) else {
            throw Failure("There's no note \"\(name)\" in this vault. Search for it, or list the notes.")
        }
        return path
    }

    public struct Part { public let path: String, text: String, lines: ClosedRange<Int>, total: Int }

    /// Lines `from`… of a note, as many as `count`; under `heading` only, when given.
    public func read(_ name: String, heading: String? = nil, from: Int = 1, count: Int = 2000) throws -> Part {
        let path = try path(of: name)
        let lines: LineDiff.Lines
        do { lines = LineDiff.Lines(try vault.read(MarkdownFile(url: root.appendingPathComponent(path)))) } catch {
            throw Failure("\(path) can't be read: \(error.localizedDescription)")
        }
        var first = max(1, from), last = lines.count
        if let heading {
            let headings = Outline.headings(in: lines.text as String), key = heading.trimmingCharacters(in: .whitespaces).lowercased()
            guard let i = headings.firstIndex(where: { $0.title.lowercased() == key }) else {
                throw Failure("\(path) has no heading \"\(heading)\". It has: " + headings.map(\.title).joined(separator: ", "))
            }
            let start = lines.line(at: headings[i].offset) + 1
            first = start + max(1, from) - 1
            if let next = headings[(i + 1)...].first(where: { $0.level <= headings[i].level }) { last = lines.line(at: next.offset) }
        }
        guard first <= last else { throw Failure("\(path) has \(last) lines.") }
        last = min(last, first + max(1, count) - 1)
        return Part(path: path, text: (first...last).map { lines.string($0 - 1) }.joined(separator: "\n"), lines: first...last, total: lines.count)
    }

    public func backlinks(of name: String) throws -> (path: String, links: [(path: String, snippet: String)]) {
        let path = try path(of: name)
        try index.reindexAll(vault: root)
        return (path, try index.backlinks(of: path).map { ($0.sourcePath, $0.snippet) })
    }

    /// The vault's notes, or those in a folder.
    public func list(in folder: String?) throws -> [String] {
        let base = root.path + "/"
        let paths = try vault.markdownFiles().map { file -> String in
            let path = file.url.standardizedFileURL.path
            return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : file.name
        }
        guard let folder = folder?.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), !folder.isEmpty else { return paths }
        let inside = folder.lowercased() + "/"
        return paths.filter { $0.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(inside.precomposedStringWithCanonicalMapping) }
    }

    public func tags() throws -> [(tag: String, notes: Int)] {
        try index.reindexAll(vault: root)
        return try index.tags()
    }

    /// The address that shows a note in the app.
    public func link(to name: String, heading: String?) throws -> URL {
        HanjiLink(.open(note: try path(of: name), place: heading.map(HanjiLink.Place.heading)), vault: root.path).url
    }
}
