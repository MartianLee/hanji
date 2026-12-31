import AppKit

/// Dynamic colors shared by SwiftUI and TextKit. Keep system colors in increased contrast.
public enum EditorPalette {
    public static let margin: CGFloat = 40
    public static let paper = pair(0xFAF9F6, 0x1C1D1B, .textBackgroundColor)
    public static let sidebar = pair(0xF1F0EB, 0x242522, .windowBackgroundColor)
    public static let ink = pair(0x302F2B, 0xE5E4DF, .textColor)
    public static let secondary = pair(0x696963, 0x999B93, .secondaryLabelColor)
    public static let accent = pair(0x48796E, 0x8BBBAA, .linkColor)
    public static let code = pair(0xEFEEE9, 0x2B2D29, .quaternaryLabelColor)
    public static let rule = pair(0xE6E4DD, 0x353731, .separatorColor)

    static let keyword = pair(0x954366, 0xDD99AE, .systemPink)
    static let typeName = pair(0x24696B, 0x87C6C0, .systemTeal)
    static let string = pair(0x506A37, 0xADCA94, .systemGreen)
    static let number = pair(0x935527, 0xE0AE80, .systemOrange)

    private static func pair(_ light: Int, _ dark: Int, _ fallback: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            if [NSAppearance.Name.accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark].contains(appearance.name) { return fallback }
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}
