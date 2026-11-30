import SwiftUI

enum BlinkTheme {
    static let aubergine = Color(nsColor: BlinkLogo.aubergine)
    static let lavender = Color(nsColor: BlinkLogo.lavender)
    static let accent = adaptive(light: 0x613BB3, dark: 0xC6B4FF)
    static let mint = Color(nsColor: BlinkLogo.mint)
    static let workspace = adaptive(light: 0xF7F6FA, dark: 0x110E17)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x1A1622)
    static let highlight = adaptive(light: 0xEEE8FA, dark: 0x262030)
    static let border = adaptive(light: 0xE5E0EC, dark: 0x2D2738)
    /// Key-cap chips on dark cards.
    static let keycap = adaptive(light: 0xF0EDF5, dark: 0x27222F)
    /// Record / stop accents.
    static let coral = adaptive(light: 0xE0553F, dark: 0xF2846F)
    static let secondaryText = adaptive(light: 0x6B6478, dark: 0x9E97AC)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
}

struct BlinkBadge: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: BlinkLogo.badge(size: size))
            .accessibilityHidden(true)
    }
}
