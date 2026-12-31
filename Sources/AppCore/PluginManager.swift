import Foundation
import ExtensionSDK

/// One entry in the plugin roster (Settings ▸ Plugins).
public struct RegisteredPlugin: Identifiable {
    public let id: String
    public let displayName: String
    let instance: any Plugin
}

public final class PluginManager: ObservableObject {
    @Published public private(set) var sidebar: [SidebarContribution] = []
    @Published public private(set) var commands: [Command] = []
    @Published public private(set) var statusItems: [StatusItem] = []
    @Published public private(set) var plugins: [RegisteredPlugin] = []
    @Published public private(set) var settingsPanes: [SettingsPane] = []
    @Published public private(set) var dailyNotes: DailyNotesService?

    /// One fresh capability per activation. A retained callback from an earlier
    /// activation cannot write through a newer session, even for the same ID.
    final class Session {
        var sidebar = Set<String>()
        var commands = Set<String>()
        var status = Set<String>()
        var settings = Set<String>()
        var languages = Set<String>()
        var providesDailyNotes = false
        var active = true
    }

    private var hosts: [String: Host] = [:]
    private var appState: AppState?
    public private(set) var registrationIssues: [String] = []

    private func accept(_ id: String, kind: String, taken: Bool) -> Bool {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !taken else {
            let message = "Rejected empty or duplicate \(kind) ID: \(id)"
            if !registrationIssues.contains(message) {
                registrationIssues.append(message)
                NSLog("%@", message)
            }
            return false
        }
        return true
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Register the roster and activate the enabled plugins.
    public func activate(_ list: [any Plugin], host: Host) {
        guard appState == nil || appState === host.appState else { return }
        appState = host.appState
        for plugin in list {
            let id = type(of: plugin).id
            guard accept(id, kind: "plugin", taken: plugins.contains { $0.id == id }) else { continue }
            plugins.append(RegisteredPlugin(id: id, displayName: type(of: plugin).displayName,
                                            instance: plugin))
            if isEnabled(id) { runActivate(plugin, id: id, state: host.appState) }
        }
    }

    // MARK: - Toggles (Obsidian-style, applied live)

    public func isEnabled(_ id: String) -> Bool {
        defaults.object(forKey: Self.key(id)) as? Bool ?? true
    }

    public func setEnabled(_ id: String, _ on: Bool) {
        guard let registered = plugins.first(where: { $0.id == id }) else { return }
        defaults.set(on, forKey: Self.key(id))
        if on {
            guard let appState, hosts[id] == nil else { return }
            runActivate(registered.instance, id: id, state: appState)
        } else {
            guard let scoped = hosts.removeValue(forKey: id), let session = scoped.session else { return }
            session.active = false
            sidebar.removeAll { session.sidebar.contains($0.id) }
            commands.removeAll { session.commands.contains($0.id) }
            statusItems.removeAll { session.status.contains($0.id) }
            settingsPanes.removeAll { session.settings.contains($0.id) }
            if session.providesDailyNotes { dailyNotes = nil }
            scoped.removeRenderers()
            registered.instance.deactivate()
        }
        objectWillChange.send()
    }

    private func runActivate(_ plugin: any Plugin, id: String, state: AppState) {
        let scoped = Host(appState: state, owner: self)
        hosts[id] = scoped
        plugin.activate(host: scoped)
    }

    private static func key(_ id: String) -> String { "io.hanji.plugin.\(id).enabled" }

    // Reserve ownership before publishing, including registrations made after activation.

    func addSidebar(_ item: SidebarContribution, session: Session?) {
        guard accept(item.id, kind: "sidebar", taken: sidebar.contains { $0.id == item.id }) else { return }
        session?.sidebar.insert(item.id)
        sidebar.append(item)
    }

    func addCommand(_ item: Command, session: Session?) {
        guard accept(item.id, kind: "commands", taken: commands.contains { $0.id == item.id }) else { return }
        session?.commands.insert(item.id)
        commands.append(item)
    }

    func addStatusItem(_ item: StatusItem, session: Session?) {
        guard accept(item.id, kind: "status", taken: statusItems.contains { $0.id == item.id }) else { return }
        session?.status.insert(item.id)
        statusItems.append(item)
    }

    func addSettingsPane(_ item: SettingsPane, session: Session?) {
        guard accept(item.id, kind: "settings", taken: settingsPanes.contains { $0.id == item.id }) else { return }
        session?.settings.insert(item.id)
        settingsPanes.append(item)
    }

    func provideDailyNotes(_ service: DailyNotesService, session: Session?) {
        guard accept("dailyNotes", kind: "service", taken: dailyNotes != nil) else { return }
        session?.providesDailyNotes = true
        dailyNotes = service
    }

    func register(_ renderer: CodeBlockRenderer, in registry: DefaultRendererRegistry, session: Session?) {
        let language = renderer.language.lowercased()
        guard accept(language, kind: "renderer", taken: registry.renderer(for: language) != nil) else { return }
        session?.languages.insert(language)
        registry.register(renderer)
    }
}
