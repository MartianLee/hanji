import Foundation
import AgentTools

private func withVault(_ body: (_ root: URL, _ index: URL) -> Void) {
    let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("hanji-tools-\(UUID().uuidString)")
    let root = base.appendingPathComponent("Vault")
    defer { try? FileManager.default.removeItem(at: base) }
    for (name, text) in [("Plan.md", "# Plan\nintro\n## Budget\nmoney #work\n### Detail\nsmall\n## Next\nend"), ("Dir/회의 노트.md", "# 회의\n[[Plan]] 검토\n한글 본문 #work/team\n"),
                         ("Dir/Other.md", "see [[Plan|the plan]]\n"), ("../Secret.md", "secret money\n"), (".hidden/H.md", "hidden money\n")] {
        let url = root.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
    body(root, base.appendingPathComponent("index.db"))
}

/// Everything in `root` and its text, to see that nothing was changed.
private func contents(_ root: URL) -> [String: String] {
    var out: [String: String] = [:]
    for case let url as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)! {
        out[url.path] = (try? String(contentsOf: url, encoding: .utf8)) ?? "folder"
    }
    return out
}

func commandLineToolChecks() {
    withVault { root, index in
        let before = contents(root)
        func run(_ arguments: String...) -> (status: Int32, out: [String], err: String) {
            var out: [String] = [], err = ""
            var tool = CommandLineTool()
            tool.indexFile = index; tool.knownVaults = { [root] }
            tool.open = { out.append("OPEN " + $0.absoluteString) }
            tool.write = { out.append($0) }; tool.writeError = { err += $0 }
            return (tool.run(arguments), out, err)
        }
        expectEqual(run("search", "money").out, ["Plan.md:4\t# Plan intro ## Budget money #work ### Detail small ## Next end"], "search: path, line and text, in the vault only")
        expectEqual(run("search", "한글", "본문").out.first?.hasPrefix("Dir/회의 노트.md:3"), true, "Korean")
        expectEqual(run("search", "plan", "-budget").out.count, 2, "-word is the search's, not an option")
        expectEqual(run("search", "nowhere").status, 1, "nothing found")
        expectEqual(run("search", "plan", "--limit", "1").out.count, 1, "--limit")
        expectEqual(run("read", "plan", "--heading=budget").out, ["## Budget\nmoney #work\n### Detail\nsmall"], "a section, with those in it")
        expectEqual(run("read", "Dir/Other.md").out, ["see [[Plan|the plan]]\n"], "a whole note, as it is")
        expectEqual(run("backlinks", "Plan").out.map { $0.split(separator: "\t")[0] }.sorted(), ["Dir/Other.md", "Dir/회의 노트.md"], "backlinks")
        expectEqual(run("list", "dir").out, ["Dir/Other.md", "Dir/회의 노트.md"], "a folder's notes")
        expectEqual(run("tags").out, ["1\t#work", "1\t#work/team"], "tags")
        expect(run("open", "Other", "--heading", "x y").out.first?.hasPrefix("OPEN hanji://open?path=Dir/Other.md&heading=x%20y&vault=/") == true, "open")
        for bad in [["read", "../Secret.md"], ["read", "/etc/hosts"], ["read", ".hidden/H.md"], ["read", "Plan", "--heading", "None"], ["open", "../Secret.md"]] {
            var tool = CommandLineTool(), out = 0
            tool.indexFile = index; tool.knownVaults = { [root] }; tool.write = { _ in out += 1 }; tool.open = { _ in out += 1 }
            expect(tool.run(bad) == 1 && out == 0, "refused: \(bad)")
        }
        for wrong in [["frobnicate"], ["search"], ["--nope", "tags"], ["list", "--limit", "x"], []] {
            var tool = CommandLineTool(); tool.knownVaults = { [root] }
            expectEqual(tool.run(wrong), 2, "used wrongly: \(wrong)")
        }
        expectEqual(run("--vault", "/nowhere/at all", "tags").status, 1, "no such vault")
        expectEqual(run("--vault", "vault", "list").out.count, 3, "a vault by name")
        try? "# New\nmoney too\n".write(to: root.appendingPathComponent("New.md"), atomically: true, encoding: .utf8)
        expectEqual(run("search", "money").out.count, 2, "a note made since is found")
        try? FileManager.default.removeItem(at: root.appendingPathComponent("New.md"))
        expectEqual(contents(root), before, "the vault is as it was")
    }
}

func mcpServerChecks() {
    withVault { root, index in
        var opened: [URL] = [], asked = 0
        let server = MCPServer(version: "9.9", vault: { asked += 1; return try VaultReader(root: root, indexFile: index) }, open: { opened.append($0) })
        func send(_ message: [String: Any]) -> [String: Any]? {
            let line = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
            guard let answer = server.answer(line) else { return nil }
            expect(!answer.contains("\n"), "one message, one line")
            return try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any]
        }
        func result(_ method: String, _ params: [String: Any] = [:]) -> [String: Any] {
            send(["jsonrpc": "2.0", "id": 7, "method": method, "params": params])?["result"] as? [String: Any] ?? [:]
        }
        func call(_ tool: String, _ arguments: [String: Any]) -> (text: String, failed: Bool) {
            let r = result("tools/call", ["name": tool, "arguments": arguments])
            return (((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "", r["isError"] as? Bool ?? true)
        }
        // With a handshake.
        let hello = result("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](), "clientInfo": ["name": "c", "version": "1"]])
        expectEqual(hello["protocolVersion"] as? String, "2025-06-18", "the client's version, when known")
        expectEqual(result("initialize", ["protocolVersion": "1999-01-01"])["protocolVersion"] as? String, "2025-11-25", "ours otherwise")
        expect(send(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil, "a notification gets no answer")
        expectEqual(result("tools/list")["resultType"] as? String, nil, "nothing new for an older client")
        expect((send(["jsonrpc": "2.0", "id": "a", "method": "ping"])?["id"] as? String) == "a", "ids come back as they were")
        // Without.
        let meta = ["_meta": ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any]()] as [String: Any]]
        let found = result("server/discover", meta)
        expectEqual(found["supportedVersions"] as? [String], ["2026-07-28"], "discover")
        expect(found["resultType"] as? String == "complete" && found["ttlMs"] is Int && found["cacheScope"] is String && found["_meta"] != nil, "with what the version asks for")
        let tools = result("tools/list", meta)
        expect(tools["resultType"] as? String == "complete" && tools["ttlMs"] is Int, "the list too")
        expectEqual((tools["tools"] as? [[String: Any]])?.count, 6, "six tools")
        let old = send(["jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": ["io.modelcontextprotocol/protocolVersion": "1900-01-01"]]])?["error"] as? [String: Any]
        expectEqual(old?["code"] as? Int, -32022, "a version it doesn't know")
        // Errors.
        func code(_ line: String) -> Int? {
            server.answer(line).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.flatMap { ($0["error"] as? [String: Any])?["code"] as? Int }
        }
        expectEqual(code("{nope"), -32700, "not JSON")
        expectEqual(code("[]"), -32600, "not a request")
        expectEqual(code(#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#), -32601, "no such method")
        expectEqual(code(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"delete_note"}}"#), -32602, "no such tool")
        expectEqual(asked, 0, "the vault isn't touched before a tool needs it")
        // Tools.
        let hits = (try? JSONSerialization.jsonObject(with: Data(call("search_notes", ["query": "money"]).text.utf8))) as? [String: Any]
        expectEqual(hits?["total"] as? Int, 1, "search")
        expectEqual((hits?["notes"] as? [[String: Any]])?.first?["line"] as? Int, 4, "with the line")
        expectEqual(call("read_note", ["note": "Plan", "from_line": 2, "lines": 2]).text, "Plan.md (lines 2–3 of 8)\n\nintro\n## Budget", "read a part")
        expect(call("read_note", ["note": "Dir/회의 노트"]).text.contains("한글 본문"), "Korean")
        expect(call("backlinks", ["note": "Plan"]).text.contains("Dir/Other.md"), "backlinks")
        expect(call("list_notes", ["folder": "Dir", "limit": 1]).text.contains("\"total\":2"), "list")
        expect(call("list_tags", [:]).text.contains("work/team"), "tags")
        expect(!call("open_in_hanji", ["note": "Plan", "heading": "Next"]).failed && opened.count == 1, "open")
        for (tool, arguments) in [("read_note", ["note": "../Secret.md"]), ("read_note", [:]), ("read_note", ["note": 5]), ("search_notes", ["query": "x", "limit": "many"]),
                                  ("open_in_hanji", ["note": "../Secret.md"]), ("read_note", ["note": "Plan", "from_line": 99])] as [(String, [String: Any])] {
            expect(call(tool, arguments).failed, "told, as a tool's error: \(tool) \(arguments)")
        }
        expect(opened.count == 1 && asked == 1, "nothing else was opened, and the vault once")
    }
}
