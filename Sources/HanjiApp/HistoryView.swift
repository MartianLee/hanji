import SwiftUI
import AppCore
import MarkdownCore
import MKSearchKit

/// What the history window lists.
enum HistoryScope: Identifiable, Hashable {
    /// One note's versions (vault-relative path).
    case note(String)
    /// Everything other apps changed in the vault.
    case others
    var id: Self { self }
}

/// Earlier versions of a note, or other apps' changes across the vault: what each
/// one changed, and a way back.
struct HistoryView: View {
    let scope: HistoryScope
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [NoteVersion] = []
    @State private var selection: NoteVersion.ID?
    @State private var comparesWithNow = false
    @State private var shown: Comparison?

    /// The comparison being shown, and what the buttons would put back.
    private struct Comparison: Equatable {
        let version: NoteVersion
        let rows: [LineDiff.Row]
        let previous: NoteVersion?
        let text: String?
        let current: String?
        /// The note still is what this version made it.
        var isCurrent: Bool { text == current }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Picker("Compare", selection: $comparesWithNow) {
                    Text("What It Changed").tag(false)
                    Text("Compared to Now").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(12)
            Divider()
            if versions.isEmpty {
                ContentUnavailableView(scope == .others ? "No Changes by Other Apps" : "No Earlier Versions",
                                       systemImage: "clock.arrow.circlepath",
                                       description: Text("Hanji keeps a version when a note changes, for 90 days."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    List(versions, selection: $selection) { row($0) }.frame(width: 250)
                    Divider()
                    comparison.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let shown {
                    if shown.isCurrent, let previous = shown.previous, previous.kind != .deleted {
                        Button("Undo This Change") { restore(previous) }.keyboardShortcut(.defaultAction)
                    } else if !shown.isCurrent, shown.text != nil {
                        Button("Restore This Version") { restore(shown.version) }.keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 900, height: 580)
        .onAppear(perform: load)
        .onChange(of: appState.searchIndexUpdatedAt) { load() }
        .task(id: [selection.map(String.init) ?? "", "\(comparesWithNow)", "\(versions.first?.id ?? 0)"]) { await compare() }
    }

    private var title: String {
        switch scope {
        case .note(let path): "Versions of \u{201C}\(Self.name(path))\u{201D}"
        case .others: "Changes by Other Apps"
        }
    }

    private static func name(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    private static func what(_ v: NoteVersion) -> String {
        switch (v.kind, v.author) {
        case (.deleted, .whileClosed): "Deleted while Hanji was closed"
        case (.deleted, _): "Deleted by another app"
        case (.created, .whileClosed): "New while Hanji was closed"
        case (.created, _): "Made by another app"
        case (_, .earlier): "Before that"
        case (_, .hanji): "Edited in Hanji"
        case (_, .others): "Changed by another app"
        case (_, .whileClosed): "Changed while Hanji was closed"
        case (_, .restored): "Restored"
        }
    }

    private func row(_ v: NoteVersion) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if scope == .others { Text(Self.name(v.path)).fontWeight(.medium).lineLimit(1).help(v.path) }
            Text(Self.what(v)).font(scope == .others ? .caption : .body)
            Text(v.time, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var comparison: some View {
        if let shown {
            if !shown.rows.contains(where: { if case .skipped = $0 { false } else { true } }) {
                ContentUnavailableView("No Differences", systemImage: "equal")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(shown.rows.enumerated()), id: \.offset) { _, row in line(row) }
                    }
                    .padding(.vertical, 8)
                }
                .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func line(_ row: LineDiff.Row) -> some View {
        switch row {
        case .same(let text): line(text, " ", .clear)
        case .removed(let text): line(text, "\u{2212}", .red.opacity(0.15))
        case .added(let text): line(text, "+", .green.opacity(0.18))
        case .skipped(let count):
            Text("\(count) unchanged lines").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, 5)
        }
    }

    private func line(_ text: String, _ sign: String, _ colour: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(sign).foregroundStyle(.secondary).frame(width: 12)
            Text(text.isEmpty ? " " : text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 10).padding(.vertical, 1)
        .background(colour)
    }

    private func load() {
        switch scope {
        case .note(let path): versions = (try? appState.history?.versions(of: path)) ?? []
        case .others: versions = (try? appState.history?.changesByOthers()) ?? []
        }
        if !versions.contains(where: { $0.id == selection }) { selection = versions.first?.id }
    }

    private func compare() async {
        guard let version = versions.first(where: { $0.id == selection }), let history = appState.history,
              let root = appState.vaultRoot else { shown = nil; return }
        let withNow = comparesWithNow
        let result = await Task.detached { () -> Comparison in
            let text = try? history.text(of: version), previous = try? history.previous(to: version)
            let current = try? String(contentsOf: root.appendingPathComponent(version.path), encoding: .utf8)
            let rows: [LineDiff.Row]
            switch (withNow ? text : previous.flatMap { try? history.text(of: $0) }, withNow ? current : text) {
            case (let old?, let new?): rows = LineDiff(from: old, to: new).rows(context: 3)
            case (let old?, nil): rows = LineDiff.Lines(old).all.map { .removed($0) }
            case (nil, let new?): rows = LineDiff.Lines(new).all.map { version.author == .earlier ? .same($0) : .added($0) }
            case (nil, nil): rows = []
            }
            return Comparison(version: version, rows: rows, previous: previous, text: text, current: current)
        }.value
        if !Task.isCancelled { shown = result }
    }

    private func restore(_ version: NoteVersion) {
        dismiss()                                  // a refusal is told by the window's own alert
        if appState.restore(version) { appState.openNote(relativePath: version.path) }
    }
}
