// Draws the background of the installer disk image.
//
// From the project root:
// swiftc Sources/Blink/BlinkLogo.swift scripts/make-dmg-background.swift -o .build/make-dmg-background
// .build/make-dmg-background
//
// The positions below must match the window and icon layout in scripts/dmg-settings.py.
import AppKit

@main
struct MakeDMGBackground {
    static let size = NSSize(width: 660, height: 420)
    static let app = NSPoint(x: 180, y: 215)           // icon centres, y measured from the top
    static let applications = NSPoint(x: 480, y: 215)
    static let labelOffset: CGFloat = 83.5              // icon centre → centre of Finder's label

    static func main() throws {
        for (scale, name) in [(1, "dmg-background.png"), (2, "dmg-background@2x.png")] {
            try render(scale: scale).write(to: URL(fileURLWithPath: "Resources/\(name)"))
        }
    }

    static func render(scale: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                            pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0)?
            .retagging(with: .sRGB) else { throw CocoaError(.fileWriteUnknown) }
        bitmap.size = size
        guard let bitmapContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Flip, so coordinates match Finder's (origin at the top left).
        let cg = bitmapContext.cgContext
        cg.translateBy(x: 0, y: size.height)
        cg.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        draw()
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    static func draw() {
        // Backdrop: aubergine with the soft colour glows of the README hero image.
        rgb(0x2B1D4A).setFill()
        NSRect(origin: .zero, size: size).fill()
        glow(rgb(0x4FA3B8, 0.75), at: NSPoint(x: 10, y: 60), radius: 300)
        glow(rgb(0x8B6CF6, 0.85), at: NSPoint(x: 350, y: -20), radius: 330)
        glow(rgb(0xF2846F, 0.85), at: NSPoint(x: 640, y: 440), radius: 330)
        glow(rgb(0x8B6CF6, 0.45), at: app, radius: 170)

        text("Drag Blink into Applications", size: 22, weight: .semibold, color: .white, centerY: 62)
        text("Then open it from there and start capturing.", size: 13, weight: .regular,
             color: NSColor.white.withAlphaComponent(0.78), centerY: 90)

        arrow()
        selection(around: NSRect(x: applications.x - 88, y: applications.y - 82, width: 176, height: 192))

        // Finder draws labels black in light mode and white in dark mode, and a background can't
        // adapt. This mid-tone keeps both readable.
        pill(center: NSPoint(x: app.x, y: app.y + labelOffset), width: 62)
        pill(center: NSPoint(x: applications.x, y: applications.y + labelOffset), width: 104)
    }

    /// The drop target is framed like an area capture: a tinted selection with corner brackets.
    static func selection(around rect: NSRect) {
        let radius: CGFloat = 22
        NSColor.white.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()

        let arm: CGFloat = 16
        let path = NSBezierPath()
        for (x, y, dx, dy) in [(rect.minX, rect.minY, 1.0, 1.0), (rect.maxX, rect.minY, -1.0, 1.0),
                               (rect.maxX, rect.maxY, -1.0, -1.0), (rect.minX, rect.maxY, 1.0, -1.0)] {
            path.move(to: NSPoint(x: x, y: y + dy * (radius + arm)))
            path.line(to: NSPoint(x: x, y: y + dy * radius))
            path.curve(to: NSPoint(x: x + dx * radius, y: y),
                       controlPoint1: NSPoint(x: x, y: y + dy * radius * 0.45),
                       controlPoint2: NSPoint(x: x + dx * radius * 0.45, y: y))
            path.line(to: NSPoint(x: x + dx * (radius + arm), y: y))
        }
        path.lineWidth = 4
        path.lineCapStyle = .round
        BlinkLogo.mint.setStroke()
        path.stroke()
    }

    static func arrow() {
        let y = app.y
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 274, y: y))
        path.line(to: NSPoint(x: 362, y: y))
        path.move(to: NSPoint(x: 342, y: y - 20))
        path.line(to: NSPoint(x: 362, y: y))
        path.line(to: NSPoint(x: 342, y: y + 20))
        path.lineWidth = 8
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        BlinkLogo.lavender.setStroke()
        path.stroke()
    }

    static func pill(center: NSPoint, width: CGFloat) {
        let height: CGFloat = 22
        rgb(0x8F74EC).setFill()
        NSBezierPath(roundedRect: NSRect(x: center.x - width / 2, y: center.y - height / 2,
                                         width: width, height: height),
                     xRadius: height / 2, yRadius: height / 2).fill()
    }

    static func text(_ string: String, size fontSize: CGFloat, weight: NSFont.Weight, color: NSColor, centerY: CGFloat) {
        let line = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: color,
        ])
        let bounds = line.size()
        line.draw(at: NSPoint(x: (size.width - bounds.width) / 2, y: centerY - bounds.height / 2))
    }

    static func glow(_ color: NSColor, at center: NSPoint, radius: CGFloat) {
        NSGradient(starting: color, ending: color.withAlphaComponent(0))?
            .draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
    }

    static func rgb(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: alpha)
    }
}
