import Foundation

/// What Hanji itself put in the vault, so a change another app made — an AI
/// tool, a sync, a script — can be told from one of its own. Every `Vault`
/// records here before it touches a file; any thread may ask.
public final class OwnWrites {
    public static let shared = OwnWrites()

    private let lock = NSLock()
    private var written: [String: [(text: Int, at: Date)]] = [:]
    private var removed: Set<String> = []
    private var placed: Set<String> = []
    /// How long a text that has since been written over still counts: whoever
    /// asks may have read the file a moment ago.
    private let recent: TimeInterval = 10

    private func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    /// By code units: a text with only its composed form changed isn't ours.
    private func number(_ text: String) -> Int {
        var hasher = Hasher()
        for unit in text.utf8 { hasher.combine(unit) }
        return hasher.finalize()
    }

    func willWrite(_ text: String, to url: URL) {
        let key = key(url), entry = (number(text), Date())
        lock.withLock {
            removed.remove(key)
            written[key] = (written[key] ?? []).filter { entry.1.timeIntervalSince($0.at) < recent } + [entry]
        }
    }

    /// A note or a folder is about to be moved, renamed or trashed.
    public func willRemove(_ url: URL) {
        let key = key(url)
        lock.withLock { removed.insert(key); placed.remove(key) }
    }

    /// An item is about to be put at `url` as it is: moved, copied, brought back.
    public func willPlace(_ url: URL) {
        let key = key(url)
        lock.withLock { placed.insert(key); removed.remove(key) }
    }

    /// Another app has put something of its own at `url`.
    public func forget(_ url: URL) {
        let key = key(url)
        lock.withLock { removed.remove(key); placed.remove(key); written[key] = nil }
    }

    /// Whether `text`, found in the file at `url`, is what Hanji wrote there.
    public func wrote(_ text: String, to url: URL) -> Bool {
        let key = key(url), number = number(text), now = Date()
        return lock.withLock {
            guard let all = written[key], let last = all.last else { return false }
            return last.text == number || all.contains { $0.text == number && now.timeIntervalSince($0.at) < recent }
        }
    }

    /// Whether Hanji took the file at `url` away, itself or with its folder.
    public func removed(_ url: URL) -> Bool {
        let key = key(url)
        return lock.withLock { removed.contains { key == $0 || key.hasPrefix($0 + "/") } }
    }

    /// Whether Hanji put the file at `url` there, itself or with its folder.
    public func placed(_ url: URL) -> Bool {
        let key = key(url)
        return lock.withLock { placed.contains { key == $0 || key.hasPrefix($0 + "/") } }
    }
}
