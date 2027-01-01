import AppKit

/// Keep AppKit layout and direct event delivery running without bringing a
/// window above the user's work. Opt into visible windows for manual debugging.
final class CheckWindow: NSWindow {
    static let visibleTests = ProcessInfo.processInfo.environment["HANJI_SHOW_TEST_WINDOWS"] == "1"

    private static func conceal(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.collectionBehavior.insert(.ignoresCycle)
    }

    func presentForChecks() {
        if Self.visibleTests {
            makeKeyAndOrderFront(nil)
        } else {
            Self.conceal(self)
            orderBack(nil)
        }
    }

    // Completion panels and link previews are separate AppKit windows.
    override func addChildWindow(_ childWin: NSWindow, ordered place: NSWindow.OrderingMode) {
        if !Self.visibleTests { Self.conceal(childWin) }
        super.addChildWindow(childWin, ordered: place)
    }
}

func backgroundWindowChecks() {
    guard !CheckWindow.visibleTests else { return }
    guard let h = EditorHarness("Sample") else { expect(false, "editor available"); return }
    defer { h.close() }
    expect(h.window.alphaValue == 0 && h.window.ignoresMouseEvents, "test window invisible and click-through")
    expect(!h.window.isKeyWindow, "test window does not request key status")
    expect(NSWorkspace.shared.frontmostApplication?.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           "checks do not take foreground application focus")
    h.caret(at: 6)
    h.type("!")
    expectEqual(h.text, "Sample!", "direct keyboard events still work")
}

/// Also catch auxiliary windows that AppKit creates for completion or preview.
func checkWindowVisibility() {
    guard !CheckWindow.visibleTests else { return }
    let shown = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0 }
    expect(shown.isEmpty, "no visible test panels: \(shown.map { String(describing: type(of: $0)) })")
}
