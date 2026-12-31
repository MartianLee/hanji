# Hanji plugin starter kit

A plugin is a SwiftPM target compiled into Hanji. A contributor can submit the
module in a pull request or distribute a fork. The plugin runs in the app process
with the same access to files. Review contributed code before building it.
Settings → Plugins controls activation of bundled modules.

## Build a working plugin

From the repository root on macOS, use Python 3 and the Swift toolchain listed
in the [build instructions](../README.md). First try the sample without changing
the app's plugin list.

```sh
swift build --target StarterPlugin
swift run Checks StarterPlugin
```

To create your own module, choose a unique name ending in `Plugin` and a stable
lowercase reverse-DNS identifier. Run the generator once.

```sh
python3 Scripts/new-plugin.py ReadingTimePlugin org.example.reading-time
swift run Checks PluginCatalog
swift run hanji
```

Open a note and press ⌘P. **Reading Time · Go to top** moves the caret to the
beginning of the note. The right sidebar shows the active note's path. In
Settings → Plugins, turn Reading Time off and on. The command and panel should
disappear and return once. Replace both examples with your feature.

The generator creates `Sources/ReadingTimePlugin/ReadingTimePlugin.swift` and
updates [Package.swift](../Package.swift) and the [catalog](../Sources/PluginCatalog/PluginCatalog.swift).
Include all three changes in your PR. The application and contract checks use
the same catalog. The original [StarterPlugin](../Sources/StarterPlugin/StarterPlugin.swift)
is only linked into Checks. No changes to app startup are needed.

## Choose a surface

| Goal | API | Example |
| --- | --- | --- |
| Run an action | `host.commands.register`, `host.workspace` | StarterPlugin |
| React to changes in the active note | `host.editor.activeNotePath`, `activeText`, `focusOffset` | OutlinePlugin |
| Show a panel or status item | `host.ui.addSidebarView`, `addStatusItem` | BacklinksPlugin, WordCountPlugin |
| Contribute settings | `host.ui.addSettingsView` | PeriodicNotesPlugin |
| Query backlinks | `host.query` | BacklinksPlugin |
| Render a code language | `host.renderers.register` | CoreRenderers |
| Open today's note when available | `host.services.dailyNotes` | CalendarPlugin |

Import [ExtensionSDK](../Sources/ExtensionSDK/ExtensionSDK.swift) and any pure
libraries you need. Keep AppCore and HanjiApp out of plugin targets. Offsets
passed to the editor use UTF-16. Throttle expensive work on active text. The
word counter illustrates a 250 ms throttle.

## Registration and teardown

- Register on the main thread. Give every contribution a stable ID, for example
  `Self.id + ".top"`. Keep the plugin ID unchanged so the user's toggle persists.
- The first registration wins within each surface. Empty IDs and duplicates
  are rejected and logged. Language keys are case-insensitive. Hanji registers
  its own commands and renderers first. Check `PluginManager.registrationIssues`
  in host tests if a contribution is missing.
- A fresh host belongs to one activation. Delayed registrations through that
  host work only while active. Keep callback captures weak. Disabling closes
  registration, removes owned contributions, refreshes rendered blocks, then
  calls `deactivate()`. Cancel subscriptions, timers and tasks there. A new
  activation can reuse the same plugin instance.
- The daily-note service has one provider. If two providers compete, disabling
  the rejected one leaves the first intact. A rejected provider must register
  again after the first leaves. Consumers should resolve the service when used.
- Host scoping manages registrations. It does not isolate native code or stop
  work the plugin has already started.

## Verify a contribution

```sh
swift run Checks PluginLifecycle PluginCatalog StarterPlugin
swift run Checks
```

[Catalog checks](../Sources/Checks/PluginCatalogChecks.swift) toggle each
module and check for collisions and leaks. Add feature checks to Sources/Checks
and register them in main.swift. For direct imports add the module to the
Checks dependencies in Package.swift. Use an isolated UserDefaults suite.
[Lifecycle checks](../Sources/Checks/PluginLifecycleChecks.swift) exercise
conflicts, late registrations, renderer cleanup and competing service owners.
The intentional conflicts produce rejection messages during this group.

When changing the generator, run `python3 Scripts/check-plugin-starter.py`.
It copies the package sources to a temporary directory, generates a demo plugin,
checks invalid inputs, then builds and runs the catalog and sample checks.
