// From the project root:
// swiftc Sources/Blink/BlinkLogo.swift scripts/make-icon.swift -o .build/make-icon
// .build/make-icon
import AppKit

@main
struct MakeBlinkIcon {
    static func main() throws {
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let iconset = work.appendingPathComponent("Blink.iconset")
        try files.createDirectory(at: iconset, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        for size in [16, 32, 128, 256, 512] {
            try render(BlinkLogo.badge(size: CGFloat(size), inset: 0.1), pixels: size)
                .write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
            try render(BlinkLogo.badge(size: CGFloat(size * 2), inset: 0.1), pixels: size * 2)
                .write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
        }

        let iconutil = Process()
        iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        iconutil.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
        try iconutil.run()
        iconutil.waitUntilExit()
        guard iconutil.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }

        try render(BlinkLogo.badge(size: 512), pixels: 512)
            .write(to: URL(fileURLWithPath: "Resources/BlinkLogo.png"))
    }

    static func render(_ image: NSImage, pixels: Int) throws -> Data {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let rect = NSRect(x: 0, y: 0, width: pixels, height: pixels)
        context.cgContext.clear(rect)
        image.draw(in: rect)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}
