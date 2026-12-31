import AppCore
import ExtensionSDK
import SwiftUI

private struct ProbeRenderer: CodeBlockRenderer {
    let language: String
    func makeView(source: String) -> AnyView { AnyView(Text(source)) }
}

private final class ProbePlugin: Plugin, DailyNotesService {
    static let id = "test.lifecycle.probe"
    var activations = 0
    var stops = 0
    var session: PluginHost?
    func activate(host: PluginHost) {
        activations += 1
        session = host
        host.commands.register(Command(id: "shared", title: "Duplicate") {})
        host.commands.register(Command(id: "probe", title: "Probe") {})
        host.ui.addSidebarView(id: "shared", title: "Duplicate") { AnyView(EmptyView()) }
        host.ui.addStatusItem(id: "shared") { AnyView(EmptyView()) }
        host.ui.addSettingsView(id: "shared", title: "Duplicate") { AnyView(EmptyView()) }
        host.renderers.register(ProbeRenderer(language: "core"))
        host.renderers.register(ProbeRenderer(language: "probe"))
        host.services.provideDailyNotes(self)
    }
    func deactivate() {
        stops += 1
        session?.commands.register(Command(id: "zombie", title: "Invalid") {})
        session = nil
    }
    func hasDailyNote(on date: Date) -> Bool { false }
    func openDailyNote(on date: Date) {}
}

private final class OtherProvider: Plugin, DailyNotesService {
    static let id = "test.lifecycle.other"
    func activate(host: PluginHost) { host.services.provideDailyNotes(self) }
    func hasDailyNote(on date: Date) -> Bool { false }
    func openDailyNote(on date: Date) {}
}

func pluginLifecycleChecks() {
    let suite = "hanji-lifecycle-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let pm = PluginManager(defaults: defaults)
    let host = Host(appState: AppState(defaults: defaults), pluginManager: pm)
    host.commands.register(Command(id: "shared", title: "Original") {})
    host.ui.addSidebarView(id: "shared", title: "Original") { AnyView(EmptyView()) }
    host.ui.addStatusItem(id: "shared") { AnyView(EmptyView()) }
    host.ui.addSettingsView(id: "shared", title: "Original") { AnyView(EmptyView()) }
    host.renderers.register(ProbeRenderer(language: "core"))
    let plugin = ProbePlugin(), other = OtherProvider()
    pm.activate([plugin, ProbePlugin(), other], host: host)
    let stale = plugin.session
    let id = ProbePlugin.id
    pm.setEnabled(id, true)
    expectEqual(pm.plugins.count, 2, "duplicate plugin IDs rejected")
    expectEqual(plugin.activations, 1, "enable idempotent")
    expectEqual(pm.commands.map(\.title), ["Original", "Probe"], "first command wins")
    expect(pm.sidebar.count == 1 && pm.statusItems.count == 1 && pm.settingsPanes.count == 1, "UI IDs unique per surface")
    expect(pm.dailyNotes === plugin, "first service wins")
    pm.setEnabled(OtherProvider.id, false)
    expect(pm.dailyNotes === plugin, "disabling rejected provider preserves active service")
    stale?.commands.register(Command(id: "late", title: "Late") {})
    pm.setEnabled(id, false)
    pm.setEnabled(id, false)
    expectEqual(plugin.stops, 1, "disable idempotent")
    expectEqual(pm.commands.map(\.title), ["Original"], "disable preserves host and removes late commands")
    expect(pm.sidebar.count == 1 && pm.statusItems.count == 1 && pm.settingsPanes.count == 1, "host UI preserved")
    expect(host.renderers.renderer(for: "probe") == nil, "renderer removed")
    expect(host.renderers.renderer(for: "core") != nil, "core renderer preserved")
    expect(pm.dailyNotes == nil, "service removed")
    pm.setEnabled(OtherProvider.id, true)
    pm.setEnabled(id, true)
    stale?.commands.register(Command(id: "stale", title: "Stale") {})
    stale?.renderers.register(ProbeRenderer(language: "stale"))
    expect(host.renderers.renderer(for: "stale") == nil, "old registration session stays invalid")
    expect(host.renderers.renderer(for: "probe") != nil, "renderer returns on enable")
    expectEqual(pm.commands.map(\.title), ["Original", "Probe"], "reactivation is isolated")
    pm.setEnabled(id, false)
    expect(pm.dailyNotes === other, "service ownership follows reactivation order")
}
