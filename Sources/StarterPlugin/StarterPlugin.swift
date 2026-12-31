import ExtensionSDK
import SwiftUI

/// Copy with Scripts/new-plugin.py. Keep all IDs stable across releases.
public struct StarterPlugin: Plugin {
    public static let id = "org.example.hanji.starter"
    public static let displayName = "Jump to Top"
    public init() {}

    public func activate(host: PluginHost) {
        host.commands.register(Command(id: Self.id + ".top", title: Self.displayName + " · Go to top") {
            [weak workspace = host.workspace] in
            workspace?.reveal(offset: 0)
        })
        host.ui.addSidebarView(id: Self.id + ".note", title: Self.displayName) { [weak host] in
            AnyView(CurrentNote(host: host))
        }
    }
}

private struct CurrentNote: View {
    weak var host: PluginHost?
    @State private var path: String?

    var body: some View {
        if let host {
            Text(path ?? "No note open")
                .font(.callout)
                .lineLimit(2)
                .onReceive(host.editor.activeNotePath) { path = $0 }
        }
    }
}
