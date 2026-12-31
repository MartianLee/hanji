import Foundation
import AppCore
import ExtensionSDK
import PluginCatalog
import StarterPlugin

func pluginCatalogChecks() {
    let suite = "hanji-catalog-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults)
    let pm = PluginManager(defaults: defaults)
    let host = Host(appState: state, pluginManager: pm)
    let plugins = PluginCatalog.makePlugins()
    pm.activate(plugins, host: host)
    expectEqual(pm.plugins.count, plugins.count, "each module has a distinct ID")
    expect(pm.registrationIssues.isEmpty, "no registration collisions in the catalog")
    func surfaces() -> [[String]] {
        [pm.commands.map(\.id).sorted(), pm.sidebar.map(\.id).sorted(),
         pm.settingsPanes.map(\.id).sorted(), pm.statusItems.map(\.id).sorted(),
         pm.dailyNotes == nil ? [] : ["daily"]]
    }
    let initial = surfaces()
    for plugin in pm.plugins {
        pm.setEnabled(plugin.id, false)
        pm.setEnabled(plugin.id, true)
        pm.setEnabled(plugin.id, true)
        expectEqual(surfaces(), initial, "toggle round trip for \(plugin.id)")
    }
    expect(pm.registrationIssues.isEmpty, "reactivation introduces no conflicts")
    for plugin in pm.plugins { pm.setEnabled(plugin.id, false) }
    expect(surfaces().allSatisfy { $0.isEmpty }, "no UI, commands or services after disabling all")
}

func starterPluginChecks() {
    let suite = "hanji-starter-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(defaults: defaults)
    let pm = PluginManager(defaults: defaults)
    let host = Host(appState: state, pluginManager: pm)
    pm.activate([StarterPlugin()], host: host)
    expectEqual(pm.sidebar.first?.id, StarterPlugin.id + ".note", "starter sidebar")
    _ = pm.sidebar.first?.makeView()
    state.pendingCursorOffset = 42
    pm.commands.first?.run()
    expectEqual(state.pendingCursorOffset, 0, "starter command reveals the top")
    pm.setEnabled(StarterPlugin.id, false)
    expect(pm.commands.isEmpty && pm.sidebar.isEmpty, "starter unload")
    pm.setEnabled(StarterPlugin.id, true)
    expect(pm.commands.count == 1 && pm.sidebar.count == 1, "starter reload")
}
