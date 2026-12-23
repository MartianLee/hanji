import Foundation
import MarkdownCore

public struct MarkdownFile: Identifiable, Hashable {
    public let url: URL
    public init(url: URL) { self.url = url }
    public var id: URL { url }
    public var name: String { url.lastPathComponent }
}

public struct Vault {
    public let root: URL
    let fm: FileManager
    /// `fileManager`: what moves, trashes and replaces files (the checks make it fail).
    public init(root: URL, fileManager: FileManager = .default) { self.root = root; fm = fileManager }

    /// All `.md` files under root, recursively, sorted by full path.
    public func markdownFiles() throws -> [MarkdownFile] {
        guard let en = fm.enumerator(at: root,
                                     includingPropertiesForKeys: nil,
                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [MarkdownFile] = []
        for case let url as URL in en where url.pathExtension.lowercased() == "md" {
            // A folder named "X.md" is a folder.
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true else { continue }
            out.append(MarkdownFile(url: url))
        }
        return out.sorted { $0.url.path < $1.url.path }
    }

    public func read(_ file: MarkdownFile) throws -> String {
        try String(contentsOf: file.url, encoding: .utf8)
    }

    /// Atomic write: write a temp file in the same directory, then replace.
    /// A symlinked note is written through to its target (replacing the link
    /// itself fails), and the temp file never outlives a failed write.
    public func write(_ text: String, to file: MarkdownFile) throws {
        OwnWrites.shared.willWrite(text, to: file.url)
        let target = file.url.resolvingSymlinksInPath()
        let tmp = try stage(text, in: target.deletingLastPathComponent())
        do {
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Write a note over whatever is at `file`, which goes to the Trash; returns
    /// where it is there (nil when there was nothing). The new text is on disk
    /// before the old note moves, and a replacement that can't be put in place
    /// puts the old one back — or throws `leftInTrash` when even that fails.
    public func writeReplacing(_ text: String, to file: MarkdownFile) throws -> URL? {
        guard fm.fileExists(atPath: file.url.path) else { try write(text, to: file); return nil }
        let tmp = try stage(text, in: file.url.deletingLastPathComponent())
        do {
            let trashed = try delete(file.url)
            OwnWrites.shared.willWrite(text, to: file.url)
            do { try fm.moveItem(at: tmp, to: file.url) } catch {
                if let trashed { try putBack(trashed, to: file.url, after: error) }
                throw error
            }
            return trashed
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Bring an item back from the Trash. Something new at its place goes to the
    /// Trash for it, and returns if the item can't come back after all.
    public func restoreFromTrash(_ trashed: URL, to original: URL) throws {
        let displaced = fm.fileExists(atPath: original.path) ? try delete(original) : nil
        if let text = try? String(contentsOf: trashed, encoding: .utf8) { OwnWrites.shared.willWrite(text, to: original) }
        OwnWrites.shared.willPlace(original)
        do { try fm.moveItem(at: trashed, to: original) } catch {
            if let displaced { try putBack(displaced, to: original, after: error) }
            throw error
        }
    }

    private func putBack(_ trashed: URL, to url: URL, after error: Error) throws {
        do { try fm.moveItem(at: trashed, to: url) } catch _ {
            throw VaultError.leftInTrash(trashed, reason: error.localizedDescription)
        }
    }

    /// `text` in a temp file in `dir`, ready to be moved into place. Named
    /// independently of the note, so a long (legal) note name can't push it past
    /// the 255-byte file-name limit and make the note unsaveable.
    private func stage(_ text: String, in dir: URL) throws -> URL {
        let tmp = dir.appendingPathComponent(".hanji-\(UUID().uuidString).tmp")
        do { try Data(text.utf8).write(to: tmp) } catch {
            try? fm.removeItem(at: tmp)              // a full disk can leave part of it
            throw error
        }
        return tmp
    }
}
