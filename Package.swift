// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "hanji",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "hanji", targets: ["HanjiApp"]),
        .executable(name: "hanji-cli", targets: ["HanjiCLI"]),
        // The extension SDK + pure libraries, exported so plugin/tooling authors
        // can build against them. (First-party plugins are compile-time — see
        // CONTRIBUTING.md — but exposing these makes the SDK a real dependency.)
        .library(name: "ExtensionSDK", targets: ["ExtensionSDK"]),
        .library(name: "MarkdownCore", targets: ["MarkdownCore"]),
        .library(name: "TemplateKit", targets: ["TemplateKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0")
    ],
    targets: [
        .target(name: "MarkdownCore"),
        .target(name: "VaultKit", dependencies: ["MarkdownCore"]),
        .target(name: "ExtensionSDK"),
        .target(name: "MKSearchKit", dependencies: ["MarkdownCore", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "AppCore", dependencies: ["VaultKit", "ExtensionSDK", "MKSearchKit", "MarkdownCore"]),
        .target(name: "WordCountPlugin", dependencies: ["ExtensionSDK"]),
        .target(name: "CoreRenderers", dependencies: ["ExtensionSDK", "VaultKit", "MarkdownCore"]),
        .target(name: "EditorEngine", dependencies: ["MarkdownCore", "ExtensionSDK"]),
        .target(name: "TemplateKit"),
        .target(name: "PeriodicNotesPlugin", dependencies: ["ExtensionSDK", "TemplateKit", "MarkdownCore"]),
        .target(name: "TemplaterPlugin", dependencies: ["ExtensionSDK", "TemplateKit"]),
        .target(name: "BacklinksPlugin", dependencies: ["ExtensionSDK"]),
        .target(name: "OutlinePlugin", dependencies: ["ExtensionSDK", "MarkdownCore"]),
        .target(name: "CalendarPlugin", dependencies: ["ExtensionSDK"]),
        .target(name: "StarterPlugin", dependencies: ["ExtensionSDK"]),
        // New plugin targets
        .target(name: "PluginCatalog", dependencies: [
            "ExtensionSDK", "WordCountPlugin", "PeriodicNotesPlugin", "TemplaterPlugin",
            "OutlinePlugin", "BacklinksPlugin", "CalendarPlugin",
            // New plugin dependencies
        ]),
        .executableTarget(name: "HanjiApp", dependencies: [
            "AppCore", "EditorEngine", "ExtensionSDK", "CoreRenderers", "PluginCatalog",
            "VaultKit", "MarkdownCore", "TemplateKit", "MKSearchKit"
        ]),
        .target(name: "AgentTools", dependencies: ["MarkdownCore", "VaultKit", "MKSearchKit"]),
        .executableTarget(name: "HanjiCLI", dependencies: ["AgentTools"]),
        .executableTarget(name: "Checks", dependencies: ["PluginCatalog", "StarterPlugin", "AgentTools", "MarkdownCore", "VaultKit", "AppCore", "ExtensionSDK", "WordCountPlugin", "EditorEngine", "TemplateKit", "PeriodicNotesPlugin", "MKSearchKit", "BacklinksPlugin", "CalendarPlugin", "OutlinePlugin", "CoreRenderers", "TemplaterPlugin"]),
    ]
)
