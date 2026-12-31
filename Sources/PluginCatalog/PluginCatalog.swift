import ExtensionSDK
import WordCountPlugin
import PeriodicNotesPlugin
import TemplaterPlugin
import OutlinePlugin
import BacklinksPlugin
import CalendarPlugin
// New plugin imports

/// Shared by app startup and the lifecycle contract checks.
public enum PluginCatalog {
    public static func makePlugins() -> [any Plugin] {
        [
            WordCountPlugin(),
            PeriodicNotesPlugin(),
            TemplaterPlugin(),
            OutlinePlugin(),
            BacklinksPlugin(),
            CalendarPlugin(),
            // New plugin instances
        ]
    }
}
