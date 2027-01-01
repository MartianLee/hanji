import Foundation
import VaultKit
import MarkdownCore

/// Puts open notes on disk: every write of a note's buffer, the order they
/// happen in, and what became of each. It alone changes a buffer's saved text
/// and conflict, so every tab showing the note sees the same state. Which note
/// is showing and what the user is told are its owner's (AppState's) business.
///
/// Called on the main thread; only the writes themselves leave it.
public final class SaveCoordinator {
    /// The notes open now: an autosave that didn't reach disk is put back on
    /// whichever of them has its file.
    private let openNotes: () -> [NoteBuffer]
    /// A buffer's text, saved text or conflict changed.
    public var onChange: () -> Void = {}
    /// A note reached disk.
    public var onWritten: () -> Void = {}
    /// A note couldn't be written; its edits are still in its buffer.
    public var onFailure: (MarkdownFile, Error) -> Void = { _, _ in }

    /// Serial, and every save goes through it: an explicit save can't land
    /// before — and be overwritten by — an older autosave still in flight.
    private let queue = DispatchQueue(label: "io.hanji.save", qos: .utility)
    /// Notes with an autosave on the queue, and the disk contents that are our
    /// own while it's there: the text before that save and the text it writes.
    /// Until it lands the note is only provisionally clean, so anything else on
    /// disk is someone else's change (a conflict), not a reason to reload.
    private var inFlight: [URL: [String]] = [:]

    /// An autosave that didn't reach disk: the write failed, or the file held a
    /// version the note hadn't seen.
    private struct Unsaved {
        enum Reason { case failed(Error), changedOnDisk(String) }
        let file: MarkdownFile, text: String, previous: String, reason: Reason
    }
    /// Autosaves that didn't reach disk, not yet applied on main. Recorded here
    /// rather than carried by the callback, so whoever needs to know now (a
    /// quit) can collect them without waiting for it. Only touched on `queue`.
    private var unsaved: [Unsaved] = []

    /// `openNotes` has to cover every note handed to `autosave`: one it leaves
    /// out would stay marked saved when its write didn't happen.
    public init(openNotes: @escaping () -> [NoteBuffer]) { self.openNotes = openNotes }

    /// Whether an autosave is still on its way to disk.
    public var hasSavesInFlight: Bool { !inFlight.isEmpty }

    // MARK: - Saving

    /// Write a note now, if it has unsaved edits. False when they are still only
    /// in memory: the write failed, or a conflict or a missing file is waiting
    /// on the user.
    @discardableResult
    public func save(_ note: NoteBuffer, in vault: Vault) -> Bool {
        guard note.isDirty else { return true }
        guard !isPaused(note) else { return false }
        return write(note, in: vault, over: note.savedText)
    }

    /// Save every one of `notes`, once the autosaves in flight have landed.
    /// Returns those whose edits are still only in memory.
    public func saveAll(_ notes: [NoteBuffer], in vault: Vault) -> [NoteBuffer] {
        settle()
        return notes.filter { !save($0, in: vault) }
    }

    /// Write a note OFF the main thread, so a save never blocks typing (iCloud
    /// writes can stall on file coordination). It is marked clean immediately so
    /// a follow-up watcher fire sees no conflict; if the write then doesn't
    /// happen, it is marked unsaved again.
    public func autosave(_ note: NoteBuffer, in vault: Vault) {
        guard note.isDirty, !isPaused(note) else { return }
        let file = note.file, text = note.text, previous = note.savedText
        note.savedText = text
        onChange()
        inFlight[file.url, default: []] += [previous, text]
        queue.async { [weak self] in
            var reason: Unsaved.Reason?
            do {
                if let disk = try Self.put(text, in: file, of: vault, over: previous) { reason = .changedOnDisk(disk) }
            } catch { reason = .failed(error) }
            if let reason {
                self?.unsaved.append(Unsaved(file: file, text: text, previous: previous, reason: reason))
            }
            let written = reason == nil
            DispatchQueue.main.async {
                guard let self else { return }
                if written { self.onWritten() } else { self.settle() }
                self.landed(file, previous, text)
            }
        }
    }

    /// Let queued writes and their main-thread callbacks finish without blocking the UI.
    func afterPendingWrites(_ completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async { completion() } }
    }

    /// Wait for the autosaves in flight, and put every one that didn't reach disk
    /// back to unsaved, with its conflict or its failure reported. Each is
    /// applied once, here or from its callback. Call it before dropping a note's
    /// buffer or moving its file: in flight, it only looks clean.
    public func settle() {
        guard hasSavesInFlight else { return }
        let missed = queue.sync { () -> [Unsaved] in
            defer { unsaved = [] }
            return unsaved
        }
        // Unsaved again only if the note still claims `text` was saved. Newest
        // first: a run of them goes back to the version before the first, the
        // last one that was on disk.
        for u in missed.reversed() {
            for note in openNotes() where note.file.url == u.file.url && note.savedText == u.text {
                note.savedText = u.previous
            }
        }
        for u in missed {
            switch u.reason {
            case .changedOnDisk(let disk):
                // Still that version: an earlier autosave failed, nobody changed it.
                for note in openNotes() where note.file.url == u.file.url && note.savedText != disk {
                    note.externalConflict = disk
                }
                onChange()
            case .failed(let error):
                onChange()
                onFailure(u.file, error)
            }
        }
    }

    // MARK: - The version on disk

    /// The file of an open note holds `disk`. A clean note takes it; one with
    /// edits — or an autosave in flight, unless it's our own text — is in
    /// conflict. (Again while the banner is up: offer what's on disk now, or
    /// "Reload" would restore a version that's already gone.) `byOthers`: it isn't
    /// something Hanji wrote there itself, for another reason than saving.
    public func diskHolds(_ disk: String, for note: NoteBuffer, byOthers: Bool = true) {
        if let own = inFlight[note.file.url] {
            guard !own.contains(disk) else { return }
            note.externalConflict = disk
        } else {
            guard disk != note.savedText else { return }
            if note.externalConflict != nil || note.isDirty {
                note.externalConflict = disk
            } else {
                if byOthers, note.beforeOthers == nil { note.beforeOthers = note.text }
                note.text = disk
                note.savedText = disk
                note.diskRevision += 1
                if let before = note.beforeOthers { note.placesChanged = LineDiff(from: before, to: disk).changes.count }
            }
        }
        onChange()
    }

    /// Settle a conflict with the version on disk, as it is now; the edits go.
    public func takeDiskVersion(_ note: NoteBuffer, in vault: Vault) {
        guard let recorded = note.externalConflict else { return }
        let disk = (try? vault.read(note.file)) ?? recorded
        note.text = disk
        note.diskRevision += 1
        note.savedText = disk
        note.externalConflict = nil
        onChange()
    }

    /// Settle a conflict with the note's own text, written over the version the
    /// user was shown. False when that didn't happen.
    @discardableResult
    public func keepMine(_ note: NoteBuffer, in vault: Vault) -> Bool {
        guard let disk = note.externalConflict else { return true }
        note.savedText = disk                        // what it's written over, so the edits are unsaved
        note.externalConflict = nil
        onChange()
        return !note.isDirty || write(note, in: vault, over: disk)
    }

    /// Write a note whose file vanished back where it was.
    @discardableResult
    public func writeBack(_ note: NoteBuffer, in vault: Vault) -> Bool {
        guard write(note, in: vault, over: nil) else { return false }
        note.missingOnDisk = false
        onChange()
        return true
    }

    // MARK: - Writing

    /// Saving waits while the user has a choice to make about the note.
    private func isPaused(_ note: NoteBuffer) -> Bool { note.externalConflict != nil || note.missingOnDisk }

    private func write(_ note: NoteBuffer, in vault: Vault, over baseline: String?) -> Bool {
        let file = note.file, text = note.text
        do {
            if let disk = try queue.sync(execute: { try Self.put(text, in: file, of: vault, over: baseline) }) {
                note.externalConflict = disk         // someone else's change we hadn't seen yet
                onChange()
                return false
            }
        } catch {
            onFailure(file, error)
            return false
        }
        note.savedText = text
        onChange()
        onWritten()
        return true
    }

    /// Write `text`, unless the file no longer holds `baseline`, the version the
    /// note last saw (or already holds `text`): that's a change we haven't seen,
    /// never written over but returned.
    private static func put(_ text: String, in file: MarkdownFile, of vault: Vault, over baseline: String?) throws -> String? {
        if let baseline, let disk = try? vault.read(file), disk != baseline, disk != text { return disk }
        try vault.write(text, to: file)
        return nil
    }

    /// An autosave finished (either way): its contents are no longer "ours in flight".
    private func landed(_ file: MarkdownFile, _ previous: String, _ text: String) {
        var own = inFlight[file.url] ?? []
        for t in [previous, text] { if let i = own.firstIndex(of: t) { own.remove(at: i) } }
        inFlight[file.url] = own.isEmpty ? nil : own
    }
}
