import Foundation
import MKSearchKit
import VaultKit

/// Turns what the index finds changed into versions of the notes, telling
/// Hanji's own changes from other apps'. Used on the reindexing queue.
final class HistoryRecorder {
    let history: NoteHistory
    private let root: URL
    /// Until the first pass over the vault is done, what it finds changed while
    /// the vault was closed, and nobody can tell by whom.
    private var isCatchingUp = true

    init(_ history: NoteHistory, root: URL) { self.history = history; self.root = root }

    func passDone() { isCatchingUp = false }

    func changed(_ change: NoteChange) {
        let url = root.appendingPathComponent(change.path), own = OwnWrites.shared
        let someone: NoteVersion.Author = isCatchingUp ? .whileClosed : .others
        switch (change.before, change.after) {
        case (_, nil):
            // A vault on a disk that went away hasn't lost its notes.
            guard !own.removed(url), FileManager.default.fileExists(atPath: root.path) else { return }
            history.record(change.path, before: change.before, after: nil, by: someone)
        case (nil, let after?):
            guard !own.wrote(after, to: url), !own.placed(url) else { return }
            own.forget(url)
            history.record(change.path, before: nil, after: after, by: someone)
        case (let before?, let after?):
            guard before != after else { return }
            history.record(change.path, before: before, after: after, by: own.wrote(after, to: url) ? .hanji : someone)
        }
    }
}
