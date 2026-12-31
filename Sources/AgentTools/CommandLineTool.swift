import Foundation

/// `hanji-cli`: the vault from a terminal, a script or an AI tool.
public struct CommandLineTool {
    public var version = "dev"
    /// The vaults opened in the app, the latest first.
    public var knownVaults: () -> [URL] = { [] }
    public var environment: [String: String] = [:]
    public var indexFile: URL?
    public var open: (URL) throws -> Void = { _ in }
    public var readLine: () -> String? = { nil }
    public var write: (String) -> Void = { _ in }
    public var writeError: (String) -> Void = { _ in }

    public init() {}

    public static let usage = """
        Usage: hanji-cli [--vault PATH|NAME] <command>

          search QUERY…        notes with all the words; "a phrase", -word, tag:, path:
          read NOTE            a note's text (--heading H for one section)
          backlinks NOTE       notes that link to it
          list [FOLDER]        the notes' paths
          tags                 every tag, with how many notes have it
          open NOTE            show it in Hanji (--heading H to go there)
          mcp                  serve these to an AI tool, over stdin and stdout

        NOTE is a path in the vault or a name, as in [[Name]]. --limit N caps search
        and list. Without --vault it's $HANJI_VAULT, or else the vault last opened in
        Hanji. Nothing here changes a note.
        """

    /// Runs one command; returns the exit status.
    public func run(_ arguments: [String]) -> Int32 {
        var words: [String] = [], options: [String: String] = [:], rest = arguments[...], onlyWords = false
        while let word = rest.popFirst() {
            if onlyWords || !word.hasPrefix("--") { words.append(word); continue }   // "-word" is a search's
            if word == "--" { onlyWords = true; continue }
            if word == "--help" { write(Self.usage); return 0 }
            if word == "--version" { write("hanji-cli \(version)"); return 0 }
            let pair = word.dropFirst(2).split(separator: "=", maxSplits: 1).map(String.init)
            guard let name = pair.first, ["vault", "heading", "limit"].contains(name),
                  let value = pair.count == 2 ? pair[1] : rest.popFirst() else { return fail("\(word)? See hanji-cli --help.", 2) }
            options[name] = value
        }
        guard let command = words.first else { writeError(Self.usage); return 2 }
        let text = words.dropFirst().joined(separator: " ")
        guard options["limit"] == nil || Int(options["limit"]!).map({ $0 > 0 }) == true else { return fail("--limit takes a number.", 2) }
        let limit = options["limit"].flatMap(Int.init)
        do {
            if command == "mcp" {
                let server = MCPServer(version: version, vault: { try self.vault(options["vault"]) }, open: open)
                while let line = readLine() { server.answer(line).map(write) }
                return 0
            }
            let needsText = ["search", "read", "backlinks", "open"].contains(command)
            guard needsText || ["list", "tags"].contains(command) else { return fail("There's no command \"\(command)\". See hanji-cli --help.", 2) }
            guard !needsText || !text.isEmpty else { return fail("\(command) needs \(command == "search" ? "something to look for" : "a note").", 2) }
            let vault = try self.vault(options["vault"])
            switch command {
            case "search":
                let found = try vault.search(text, limit: limit ?? 20)
                for hit in found.hits { write("\(hit.path)\(hit.line.map { ":\($0)" } ?? "")\t\(hit.snippet)") }
                if found.total > found.hits.count { writeError("\(found.hits.count) of \(found.total) notes; --limit shows more") }
                return found.hits.isEmpty ? 1 : 0                         // as grep does
            case "read": write(try vault.read(text, heading: options["heading"], count: .max / 2).text)
            case "backlinks": for link in try vault.backlinks(of: text).links { write("\(link.path)\t\(link.snippet)") }
            case "list": try vault.list(in: text).prefix(limit ?? .max).forEach(write)
            case "tags": for tag in try vault.tags() { write("\(tag.notes)\t#\(tag.tag)") }
            default: try open(try vault.link(to: text, heading: options["heading"]))
            }
            return 0
        } catch {
            return fail((error as? VaultReader.Failure)?.message ?? error.localizedDescription, 1)
        }
    }

    private func fail(_ message: String, _ status: Int32) -> Int32 { writeError("hanji-cli: \(message)"); return status }

    private func vault(_ asked: String?) throws -> VaultReader {
        let known = knownVaults()
        guard let asked = asked ?? environment["HANJI_VAULT"].flatMap({ $0.isEmpty ? nil : $0 }) else {
            guard let last = known.first else { throw VaultReader.Failure("Which vault? Open one in Hanji, or give --vault PATH.") }
            return try VaultReader(root: last, indexFile: indexFile)
        }
        let byName = asked.contains("/") ? nil : known.first { $0.lastPathComponent.lowercased() == asked.lowercased() }
        return try VaultReader(root: byName ?? URL(fileURLWithPath: (asked as NSString).expandingTildeInPath), indexFile: indexFile)
    }
}
