import SwiftUI

enum BlinkTheme {
    static let aubergine = Color(nsColor: BlinkLogo.aubergine)
    static let lavender = Color(nsColor: BlinkLogo.lavender)
    static let accent = adaptive(light: 0x613BB3, dark: 0xC6B4FF)
    static let workspace = adaptive(light: 0xF7F6FA, dark: 0x19171F)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x24212C)
    static let highlight = adaptive(light: 0xEEE8FA, dark: 0x342941)
    static let border = adaptive(light: 0xE5E0EC, dark: 0x3D3749)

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
