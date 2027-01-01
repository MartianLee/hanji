import Foundation

/// A node in the vault's sidebar file tree: folders (with children, possibly
/// empty) and markdown files (leaves, `children == nil`).
public struct FileNode: Identifiable, Hashable {
    public let url: URL
    public let isDirectory: Bool
    public var children: [FileNode]?

    public init(url: URL, isDirectory: Bool, children: [FileNode]?) {
        self.url = url
        self.isDirectory = isDirectory
        self.children = children
    }

    public var id: URL { url }
    public var name: String { url.lastPathComponent }
}

public enum VaultError: Error, LocalizedError {
    case invalidName
    case nameTaken(String)
    case cannotMoveIntoItself
    /// A note being replaced is in the Trash, at this URL: its replacement
    /// couldn't be put in place, and neither could it be put back.
    case leftInTrash(URL, reason: String)

    public var errorDescription: String? {
        switch self {
        case .invalidName: return "That name can\u{2019}t be used: a name can\u{2019}t be empty, start with \u{201C}.\u{201D}, or contain \u{201C}/\u{201D}."
        case .nameTaken(let name): return "\u{201C}\(name)\u{201D} already exists here."
        case .cannotMoveIntoItself: return "A folder can\u{2019}t be moved into itself."
        case .leftInTrash(_, let reason): return reason
        }
    }
}

/// Sidebar sort order. Folders always group first: by name (direction follows
/// only for the name sorts); files by the chosen criterion (name tiebreak).
public enum TreeSort: String, CaseIterable {
    case nameAsc, nameDesc, modifiedDesc, modifiedAsc, createdDesc, createdAsc
}

extension Vault {
    /// The vault's folder + `.md` hierarchy: folders first (empty ones kept),
    /// hidden entries (incl. `.obsidian`) and non-markdown files skipped.
    public func tree(sort: TreeSort = .nameAsc) throws -> [FileNode] {
        try nodes(in: root, sort: sort)
    }

    private func nodes(in dir: URL, sort: TreeSort) throws -> [FileNode] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .creationDateKey]
        let entries = (try? fm.contentsOfDirectory(at: dir,
                                                   includingPropertiesForKeys: keys,
                                                   options: [.skipsHiddenFiles])) ?? []
        struct Entry { let node: FileNode; let modified: Date; let created: Date }
        var folders: [Entry] = []
        var files: [Entry] = []
        for url in entries {
            let rv = try? url.resourceValues(forKeys: Set(keys))
            let modified = rv?.contentModificationDate ?? .distantPast
            let created = rv?.creationDate ?? .distantPast
            if rv?.isDirectory ?? false {
                folders.append(Entry(node: FileNode(url: url, isDirectory: true,
                                                    children: try nodes(in: url, sort: sort)),
                                     modified: modified, created: created))
            } else if url.pathExtension.lowercased() == "md" {
                files.append(Entry(node: FileNode(url: url, isDirectory: false, children: nil),
                                   modified: modified, created: created))
            }
        }
        func byName(_ a: Entry, _ b: Entry) -> Bool {
            a.node.name.localizedCaseInsensitiveCompare(b.node.name) == .orderedAscending
        }
        let sortedFolders = folders.sorted { sort == .nameDesc ? byName($1, $0) : byName($0, $1) }
        let sortedFiles = files.sorted { a, b in
            switch sort {
            case .nameAsc: return byName(a, b)
            case .nameDesc: return byName(b, a)
            case .modifiedDesc: return a.modified != b.modified ? a.modified > b.modified : byName(a, b)
            case .modifiedAsc: return a.modified != b.modified ? a.modified < b.modified : byName(a, b)
            case .createdDesc: return a.created != b.created ? a.created > b.created : byName(a, b)
            case .createdAsc: return a.created != b.created ? a.created < b.created : byName(a, b)
            }
        }
        return (sortedFolders + sortedFiles).map(\.node)
    }

    // MARK: - File management

    /// Create an empty note (default "Untitled", auto-suffixed on collision) and
    /// return its URL. `name` may omit the `.md` extension.
    @discardableResult
    public func createNote(inFolder folder: URL? = nil, name: String? = nil) throws -> URL {
        let dir = folder ?? root
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var base = (name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
        if base.lowercased().hasSuffix(".md") { base = String(base.dropLast(3)) }
        let url = availableURL(in: dir, base: base, ext: "md")
        // A sync client may have claimed the name after availableURL checked it.
        // Never turn a losing create into a replacement.
        try Data().write(to: url, options: .withoutOverwriting)
        OwnWrites.shared.willWrite("", to: url)
        return url
    }

    /// Create a folder (default "Untitled", auto-suffixed) and return its URL.
    @discardableResult
    public func createFolder(inFolder folder: URL? = nil, name: String? = nil) throws -> URL {
        let dir = folder ?? root
        let base = (name?.trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
        let url = availableURL(in: dir, base: base, ext: nil)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Rename within the same parent. Files keep/normalize their `.md` extension.
    /// Throws `VaultError.nameTaken` on collision and `.invalidName` for a name
    /// that is empty, contains a path (`/`, `..`), or starts with a dot (it
    /// would vanish from the tree, which skips hidden files). A rename that only
    /// changes letter case is allowed even though the disk sees the same name.
    @discardableResult
    public func rename(_ url: URL, to newName: String) throws -> URL {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix(".") else {
            throw VaultError.invalidName
        }
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        var finalName = trimmed
        if !isDir && !finalName.lowercased().hasSuffix(".md") { finalName += ".md" }
        let dest = url.deletingLastPathComponent().appendingPathComponent(finalName)
        if dest.standardizedFileURL == url.standardizedFileURL { return url }
        let caseOnly = dest.lastPathComponent.lowercased() == url.lastPathComponent.lowercased()
        guard caseOnly || !fm.fileExists(atPath: dest.path) else {
            throw VaultError.nameTaken(finalName)
        }
        OwnWrites.shared.willRemove(url)
        OwnWrites.shared.willPlace(dest)
        try fm.moveItem(at: url, to: dest)
        return dest
    }

    /// Move a note or folder to the Trash (recoverable — never a permanent delete).
    /// Returns the item's URL inside the Trash so the operation can be undone.
    @discardableResult
    public func delete(_ url: URL) throws -> URL? {
        var trashed: NSURL?
        OwnWrites.shared.willRemove(url)
        try fm.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Copy a note or folder next to the original with an auto-suffixed name.
    @discardableResult
    public func duplicate(_ url: URL) throws -> URL {
        let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        let dir = url.deletingLastPathComponent()
        let base = isDir ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let dest = availableURL(in: dir, base: base, ext: isDir ? nil : "md")
        OwnWrites.shared.willPlace(dest)
        try fm.copyItem(at: url, to: dest)
        return dest
    }

    /// Copy an external `.md` file into the vault (the source is untouched).
    @discardableResult
    public func importNote(from source: URL, into folder: URL?) throws -> URL {
        guard source.pathExtension.lowercased() == "md" else { throw VaultError.invalidName }
        let dir = folder ?? root
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = availableURL(in: dir, base: source.deletingPathExtension().lastPathComponent, ext: "md")
        OwnWrites.shared.willPlace(dest)
        try fm.copyItem(at: source, to: dest)
        return dest
    }

    /// Move a note or folder into another folder (same name kept). Same-parent
    /// moves are a no-op; moving a folder into itself/a descendant and name
    /// collisions throw.
    @discardableResult
    public func move(_ url: URL, into folder: URL) throws -> URL {
        let src = url.standardizedFileURL
        let dstDir = folder.standardizedFileURL
        if src.deletingLastPathComponent().path == dstDir.path { return url }
        if dstDir.path == src.path || dstDir.path.hasPrefix(src.path + "/") {
            throw VaultError.cannotMoveIntoItself
        }
        let dest = dstDir.appendingPathComponent(src.lastPathComponent)
        guard !fm.fileExists(atPath: dest.path) else {
            throw VaultError.nameTaken(src.lastPathComponent)
        }
        OwnWrites.shared.willRemove(src)
        OwnWrites.shared.willPlace(dest)
        try fm.moveItem(at: src, to: dest)
        return dest
    }

    private func availableURL(in dir: URL, base: String, ext: String?) -> URL {
        func candidate(_ i: Int) -> URL {
            let name = i == 0 ? base : "\(base) \(i)"
            let url = dir.appendingPathComponent(name)
            return ext.map { url.appendingPathExtension($0) } ?? url
        }
        var i = 0
        while fm.fileExists(atPath: candidate(i).path) { i += 1 }
        return candidate(i)
    }
}
