import Foundation
import AgentTools

setvbuf(stdout, nil, _IOLBF, 0)                          // each MCP answer goes out at once
var tool = CommandLineTool()
tool.environment = ProcessInfo.processInfo.environment
// In Hanji.app/Contents/Helpers: the app's version.
let contents = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent()
if let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")), let version = info["CFBundleShortVersionString"] as? String {
    tool.version = version
}
tool.knownVaults = {
    (UserDefaults(suiteName: "io.hanji.app")?.stringArray(forKey: "io.hanji.recentVaults") ?? []).map { URL(fileURLWithPath: $0) }
}
tool.open = { url in
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = [url.absoluteString]
    open.standardOutput = FileHandle.nullDevice          // stdout is the protocol's
    open.standardError = FileHandle.nullDevice
    try open.run()
    open.waitUntilExit()
    guard open.terminationStatus == 0 else { throw VaultReader.Failure("Hanji couldn't be opened. Is it installed?") }
}
tool.readLine = { readLine(strippingNewline: true) }
tool.write = { print($0) }
tool.writeError = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
exit(tool.run(Array(CommandLine.arguments.dropFirst())))
