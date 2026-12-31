import SwiftUI
import AppKit
import AppCore
import EditorEngine

struct SettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var pluginManager: PluginManager
    @State private var escape = SettingsEscape.Target()

    var body: some View {
        TabView {
            appearanceTab
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            vaultTab
                .tabItem { Label("Vault", systemImage: "folder") }
            toolsTab
                .tabItem { Label("AI Tools", systemImage: "terminal") }
            pluginsTab
                .tabItem { Label("Plugins", systemImage: "puzzlepiece.extension") }
            // Each enabled plugin's own settings; a pane leaves with its plugin.
            ForEach(pluginManager.settingsPanes) { pane in
                pane.makeView()
                    .tabItem { Label(pane.title, systemImage: "gearshape") }
            }
        }
        .frame(width: 480, height: 380)
        // Esc closes Settings. With a text field focused, the field sees Esc first
        // (a completion list closes on the first press) and this runs only if it
        // passes; with nothing focused, SwiftUI never reports Esc, so a window-
        // scoped key monitor does it.
        .onExitCommand { SettingsEscape.close(escape.window) }
        .background(SettingsEscape(target: escape))
    }

    /// Obsidian-style appearance settings.
    private var appearanceTab: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Font size").font(.headline)
                    Spacer()
                    Text("\(Int(appState.fontSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Reset") { appState.fontSize = AppState.defaultFontSize }
                        .disabled(appState.fontSize == AppState.defaultFontSize)
                }
                Text("Change the default font size of the editor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $appState.fontSize, in: 12...24, step: 1)
            }
            .padding(.vertical, 4)
            Divider().padding(.vertical, 8)
            fontSetting("Text font", "Everything but code: body text, headings and the note title.",
                        selection: $appState.textFont,
                        builtIn: [("System (San Francisco)", ""), ("Serif (New York)", EditorFonts.systemSerif)],
                        families: Self.textFamilies,
                        sample: EditorFonts.text(appState.textFont, size: 14),
                        sampleText: "The quick brown fox · 다람쥐 헌 쳇바퀴에 타고파")
            Divider().padding(.vertical, 8)
            fontSetting("Code font", "Code blocks, inline code and frontmatter.",
                        selection: $appState.codeFont,
                        builtIn: [("System (SF Mono)", "")],
                        families: Self.codeFamilies,
                        sample: EditorFonts.code(appState.codeFont, size: 13),
                        sampleText: "let total = items.count // 0O 1lI")
            Divider().padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 4) {
                Text("Theme").font(.headline)
                Picker("Theme", selection: $appState.theme) {
                    Text("System").tag(AppearanceTheme.system)
                    Text("Light").tag(AppearanceTheme.light)
                    Text("Dark").tag(AppearanceTheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.vertical, 4)
            Divider().padding(.vertical, 8)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Line height").font(.headline)
                    Spacer()
                    Text(String(format: "%.2f", appState.lineHeight))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Reset") { appState.lineHeight = AppState.defaultLineHeight }
                        .disabled(appState.lineHeight == AppState.defaultLineHeight)
                }
                Text("Space between the lines of the editor\u{2019}s body text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $appState.lineHeight, in: AppState.lineHeightRange, step: 0.05)
            }
            .padding(.vertical, 4)
            Divider().padding(.vertical, 8)
            Toggle(isOn: $appState.readableLineLength) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Readable line length").font(.headline)
                    Text("Keep the text in a centred column instead of spanning the window.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .padding(.vertical, 4)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(20)
        }
    }

    /// Installed families, listed once: the font manager is slow to ask and
    /// they don't change while Settings is open.
    private static let textFamilies = EditorFonts.textFamilies
    private static let codeFamilies = EditorFonts.codeFamilies

    /// A font menu (the system's own first, then every installed family) with a
    /// line of sample text in the current choice.
    private func fontSetting(_ title: String, _ caption: String, selection: Binding<String>,
                             builtIn: [(String, String)], families: [String],
                             sample: NSFont, sampleText: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Picker(title, selection: selection) {
                    ForEach(builtIn, id: \.1) { Text($0.0).tag($0.1) }
                    // A family chosen earlier and since uninstalled: keep it
                    // selectable so the menu shows what's stored (text falls back
                    // to the system font meanwhile).
                    if !EditorFonts.isAvailable(selection.wrappedValue) {
                        Text("\(selection.wrappedValue) (not installed)").tag(selection.wrappedValue)
                    }
                    Divider()
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Text(caption).font(.caption).foregroundStyle(.secondary)
            Text(sampleText)
                .font(Font(sample as CTFont))
                .lineLimit(1)
                .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    /// Obsidian-style plugin toggles (applied live).
    private var pluginsTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(pluginManager.plugins) { plugin in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(plugin.displayName)
                        Text(plugin.id).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { pluginManager.isEnabled(plugin.id) },
                        set: { pluginManager.setEnabled(plugin.id, $0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                .padding(.vertical, 4)
                Divider()
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(20)
    }

    /// How an AI tool, a script or a terminal gets at the vault.
    private var toolsTab: some View {
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/hanji-cli").path
        return VStack(alignment: .leading, spacing: 12) {
            Text("AI tools").font(.headline)
            Text("An AI tool that speaks MCP can search your notes, read them, follow the links to them and show them here. It can\u{2019}t change a note this way; what it writes to the files itself is kept under File \u{25B8} Changes by Other Apps.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            command("Claude Code", "claude mcp add --scope user hanji -- \"\(cli)\" mcp")
            command("Codex", "codex mcp add hanji -- \"\(cli)\" mcp")
            command("Others, in their MCP settings", "{\"mcpServers\":{\"hanji\":{\"command\":\"\(cli)\",\"args\":[\"mcp\"]}}}")
            Divider()
            Text("Command line").font(.headline)
            command("Search, read, backlinks and more", "\"\(cli)\" --help")
            Text("They use the vault you opened last.").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(20)
    }

    private func command(_ title: String, _ text: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(text).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(text)
            }
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            .accessibilityLabel("Copy the command for \(title)")
        }
    }

    private var vaultTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vault").font(.headline)
            Text(appState.vaultRoot?.path ?? "No vault open").foregroundStyle(.secondary)

            Divider()
            HStack {
                Text("Recent vaults").font(.headline)
                Spacer()
                Button("Clear", role: .destructive) { appState.clearRecents() }
                    .disabled(appState.recentVaults.isEmpty)
            }
            if appState.recentVaults.isEmpty {
                Text("None").foregroundStyle(.secondary)
            } else {
                // Up to 8 recents — scroll instead of overflowing the fixed window.
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(appState.recentVaults, id: \.self) { url in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(url.lastPathComponent)
                                    Text(url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("Open") { appState.openVault(at: url) }
                                    .disabled(!FileManager.default.fileExists(atPath: url.path))
                                Button("Remove") { appState.removeRecent(url) }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }
}

/// Closes the Settings window on Esc (see SettingsView). Never mid-composition:
/// with an input method (e.g. Korean) Esc belongs to the text being composed.
struct SettingsEscape: NSViewRepresentable {
    /// The window this view sits in, for `onExitCommand` (which gets no window of its own).
    final class Target { weak var window: NSWindow? }
    let target: Target

    static func close(_ window: NSWindow?) {
        guard let window else { return }
        if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { return }
        window.performClose(nil)
    }

    func makeNSView(context: Context) -> NSView { MonitorView(target: target) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class MonitorView: NSView {
        private let target: Target
        private var monitor: Any?

        init(target: Target) {
            self.target = target
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("not used from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            target.window = window
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                // Only this window, only Esc, and only when no text field is
                // focused — a focused field goes through onExitCommand instead.
                guard event.keyCode == 53, let window = self?.window, event.window === window,
                      !(window.firstResponder is NSTextView) else { return event }
                SettingsEscape.close(window)
                return nil
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}
