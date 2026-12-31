import SwiftUI
import EditorEngine
import AppCore
import MarkdownCore
import MKSearchKit

/// Obsidian-style sidebar search: debounced query over the vault FTS index,
/// snippets with highlighted matches, ⏎/click jumps to the match.
struct SearchPanelView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var uiState: UIState

    @State private var query = ""
    @State private var results = SearchResults.none
    @FocusState private var focused: Bool

    // Vault-wide replace. The match count is only computed when the user asks to
    // replace — scanning every note on each keystroke would stall the panel, and
    // the confirmation sheet is the preview.
    @State private var replaceText = ""
    @State private var caseSensitive = true
    @State private var preview: [AppState.ReplacePreviewRow] = []
    @State private var confirming = false
    @State private var lastResult: String?

    /// A query someone asked for (a clicked `#tag`), taken once.
    private func takeSearchRequest() {
        guard let request = uiState.searchRequest else { return }
        query = request
        uiState.searchRequest = nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).imageScale(.small)
                TextField("Search in vault", text: $query)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($focused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                Button {
                    uiState.replaceVisible.toggle()
                } label: {
                    Image(systemName: "arrow.2.squarepath")
                }
                .buttonStyle(.plain)
                .foregroundStyle(uiState.replaceVisible ? Color.accentColor : .secondary)
                .help("Replace in vault (⌥⇧⌘F)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(nsColor: EditorPalette.sidebar))

            if uiState.replaceVisible {
                Divider()
                // Two rows, not one: the sidebar is ~280pt and a field plus two
                // controls on a single line truncates every label.
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.2.squarepath")
                            .foregroundStyle(.secondary).imageScale(.small)
                        TextField("Replace with", text: $replaceText)
                            .textFieldStyle(.plain)
                            .font(.callout)
                    }
                    HStack(spacing: 6) {
                        Toggle("Aa", isOn: $caseSensitive)
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .help("Match case")
                        Spacer(minLength: 0)
                        Button("Replace All") { startReplace() }
                            .controlSize(.small)
                            .disabled(query.isEmpty)
                    }
                    if let lastResult {
                        Text(lastResult)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(nsColor: EditorPalette.sidebar))
            }
            Divider()

            if query.isEmpty {
                Spacer()
                Text("Type to search the vault").font(.callout).foregroundStyle(.secondary)
                if !uiState.replaceVisible { operatorHelp }
                Spacer()
            } else if results.hits.isEmpty {
                Spacer()
                Text("No results").font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                List(results.hits) { hit in
                    Button { open(hit) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(hit.title).fontWeight(.medium).lineLimit(1)
                                Spacer(minLength: 0)
                                if hit.matchCount > 0 {
                                    Text("\(hit.matchCount)")
                                        .font(.caption2).monospacedDigit()
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                        .help(hit.matchCount == 1 ? "1 match in the note" : "\(hit.matchCount) matches in the note")
                                }
                            }
                            Text(highlighted(hit))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.sidebar)
            }
        }
        .onAppear {
            focused = true
            takeSearchRequest()
            // Test/E2E hook: pre-fill a query for screenshot runs.
            if query.isEmpty, let q = ProcessInfo.processInfo.environment["HANJI_SEARCH"] {
                query = q
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(200))   // debounce
            guard !Task.isCancelled else { return }
            runSearch()
        }
        .onChange(of: appState.searchIndexUpdatedAt) { _, _ in runSearch() }
        .onChange(of: uiState.replaceVisible) { _, _ in runSearch() }
        .onChange(of: uiState.searchFocusToken) { _, _ in focused = true }
        .onChange(of: uiState.searchRequest) { _, _ in takeSearchRequest() }
        .alert("Replace in vault?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) { }
            Button("Replace All", role: .destructive) { applyReplace() }
        } message: {
            Text(confirmMessage)
        }
    }

    /// What can be typed besides words, while there's nothing typed.
    private var operatorHelp: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            ForEach([("\"some words\"", "exactly that"), ("-word", "without it"),
                     ("path:folder", "in a folder or file name"), ("tag:name", "with a tag")], id: \.0) { typed, meaning in
                GridRow {
                    Text(typed).font(.caption.monospaced())
                    Text(meaning).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 8)
    }

    private var countLabel: String {
        let notes = results.total == 1 ? "1 note" : "\(results.total) notes"
        return results.hits.count < results.total ? "First \(results.hits.count) of \(notes)" : notes
    }

    private var confirmMessage: String {
        let occurrences = preview.reduce(0) { $0 + $1.count }
        guard occurrences > 0 else { return "No notes contain “\(query)”." }
        let notes = preview.count == 1 ? "1 note" : "\(preview.count) notes"
        return "Replace \(occurrences) occurrence\(occurrences == 1 ? "" : "s") of “\(query)” "
             + "with “\(replaceText)” across \(notes).\n\nThis rewrites files on disk. "
             + "Undo with ⌥⌘Z."
    }

    /// Count first, then ask. The count is the preview, so the user never fires a
    /// vault-wide rewrite without seeing its size.
    private func startReplace() {
        guard !query.isEmpty else { return }
        preview = appState.previewReplaceInVault(find: query, caseSensitive: caseSensitive)
        lastResult = nil
        confirming = true
    }

    private func applyReplace() {
        let summary = appState.replaceInVault(find: query, with: replaceText,
                                              caseSensitive: caseSensitive)
        lastResult = summary.occurrences == 0
            ? "Nothing replaced."
            : "Replaced \(summary.occurrences) in \(summary.files) note\(summary.files == 1 ? "" : "s")."
        runSearch()
    }

    private func runSearch() {
        guard !query.isEmpty, let index = appState.searchIndex else { results = .none; return }
        // Replacing takes the field as it is, operators and all: show the notes
        // that has to do with, not the ones a search for it would find.
        results = (try? index.results(for: uiState.replaceVisible ? .literal(query) : SearchQuery(query))) ?? .none
    }

    private func open(_ hit: SearchHit) {
        appState.openNote(relativePath: hit.path)
        appState.pendingCursorOffset = hit.firstMatchOffset
    }

    /// Rebuild the snippet as an AttributedString, bolding each match range
    /// (UTF-16 slicing — ranges may repeat, so slice rather than search).
    private func highlighted(_ hit: SearchHit) -> AttributedString {
        let ns = hit.snippet as NSString
        var out = AttributedString()
        var cursor = 0
        for range in hit.matchRanges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= cursor, range.upperBound <= ns.length else { continue }
            out += AttributedString(ns.substring(with: NSRange(location: cursor, length: range.lowerBound - cursor)))
            var match = AttributedString(ns.substring(with: NSRange(location: range.lowerBound,
                                                                    length: range.upperBound - range.lowerBound)))
            match.font = .caption.bold()
            match.foregroundColor = .accentColor
            out += match
            cursor = range.upperBound
        }
        out += AttributedString(ns.substring(from: cursor))
        return out
    }
}
