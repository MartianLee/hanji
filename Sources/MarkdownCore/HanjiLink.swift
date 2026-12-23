import Foundation

/// A `hanji://` address: how another app, a script or an AI tool shows something
/// in Hanji. It only ever shows; it can't create or change a note.
///
///     hanji://open?path=Folder/Note.md   (or note=Name; &heading=…, &line=…)
///     hanji://search?query=tag:work report
///     hanji://changes                    what other apps changed
///
/// Each takes `&vault=`, the name or the path of a vault opened before.
public struct HanjiLink: Equatable {
    public enum Place: Equatable { case heading(String), line(Int) }
    public enum Action: Equatable {
        /// By vault-relative path or by name, as `[[…]]` finds it.
        case open(note: String, place: Place?)
        case search(String)
        case changes
    }
    public let action: Action
    public let vault: String?

    public init(_ action: Action, vault: String? = nil) { self.action = action; self.vault = vault }

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "hanji", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // "+" for a space, as forms and many tools write it.
        var values: [String: String] = [:]
        for item in (parts.percentEncodedQuery ?? "").split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0)
            }
            if pair.count == 2, !pair[1].isEmpty { values[pair[0].lowercased()] = pair[1] }
        }
        vault = values["vault"]
        switch (parts.host ?? parts.path).lowercased() {
        case "open":
            guard let note = values["path"] ?? values["note"] else { return nil }
            let line = values["line"].flatMap(Int.init).flatMap { $0 > 0 ? Place.line($0) : nil }
            action = .open(note: note, place: values["heading"].map(Place.heading) ?? line)
        case "search":
            guard let query = values["query"] else { return nil }
            action = .search(query)
        case "changes": action = .changes
        default: return nil
        }
    }

    public var url: URL {
        let name: String
        var values: [(String, String)] = []
        switch action {
        case .open(let note, let place):
            name = "open"
            values.append((note.lowercased().hasSuffix(".md") ? "path" : "note", note))
            switch place {
            case .heading(let heading): values.append(("heading", heading))
            case .line(let line): values.append(("line", String(line)))
            case nil: break
            }
        case .search(let query): name = "search"; values.append(("query", query))
        case .changes: name = "changes"
        }
        if let vault { values.append(("vault", vault)) }
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        let query = values.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
        return URL(string: "hanji://\(name)" + (query.isEmpty ? "" : "?" + query))!
    }
}
