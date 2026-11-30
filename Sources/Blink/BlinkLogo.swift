import AppKit

/// Shared artwork for the menu bar, in-app wordmark, and packaged Dock icon.
enum BlinkLogo {
    static let aubergine = NSColor(srgbRed: 0.13, green: 0.09, blue: 0.20, alpha: 1)
    static let lavender = NSColor(srgbRed: 0.73, green: 0.65, blue: 1, alpha: 1)
    static let mint = NSColor(srgbRed: 0.66, green: 0.96, blue: 0.80, alpha: 1)

    static func template(size: CGFloat = 18) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawMark(in: rect, frame: .black, eyes: .black)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Blink"
        return image
    }

    /// The bare mark (corners, eye and wink) in one colour, without the tile.
    static func mark(size: CGFloat, color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            drawMark(in: rect, frame: color, eyes: color)
            return true
        }
    }

    static func badge(size: CGFloat, inset: CGFloat = 0) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let tile = rect.insetBy(dx: rect.width * inset, dy: rect.height * inset)
            let radius = tile.width * 0.24
            let shape = NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius)
            let top = NSColor(srgbRed: 0.28, green: 0.20, blue: 0.43, alpha: 1)
            NSGradient(starting: aubergine, ending: top)?.draw(in: shape, angle: 75)

            NSColor.white.withAlphaComponent(0.15).setStroke()
            let edge = tile.insetBy(dx: tile.width * 0.009, dy: tile.height * 0.009)
            let border = NSBezierPath(roundedRect: edge, xRadius: radius, yRadius: radius)
            border.lineWidth = tile.width * 0.014
            border.stroke()

            let mark = tile.insetBy(dx: tile.width * 0.16, dy: tile.height * 0.16)
            drawMark(in: mark, frame: lavender, eyes: mint)
            return true
        }
    }

    private static func drawMark(in rect: NSRect, frame: NSColor, eyes: NSColor) {
        let width = rect.width
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * width, y: rect.minY + y * width)
        }

        let corners = NSBezierPath()
        corners.move(to: point(0.13, 0.53))
        corners.line(to: point(0.13, 0.74))
        corners.curve(to: point(0.26, 0.87), controlPoint1: point(0.13, 0.82), controlPoint2: point(0.18, 0.87))
        corners.line(to: point(0.46, 0.87))
        corners.move(to: point(0.54, 0.13))
        corners.line(to: point(0.74, 0.13))
        corners.curve(to: point(0.87, 0.26), controlPoint1: point(0.82, 0.13), controlPoint2: point(0.87, 0.18))
        corners.line(to: point(0.87, 0.47))
        corners.lineWidth = width * 0.11
        corners.lineCapStyle = .round
        frame.setStroke()
        corners.stroke()

        let pupil = point(0.34, 0.49)
        eyes.setFill()
        NSBezierPath(ovalIn: NSRect(x: pupil.x - width * 0.075, y: pupil.y - width * 0.075,
                                   width: width * 0.15, height: width * 0.15)).fill()
        let wink = NSBezierPath()
        wink.move(to: point(0.52, 0.47))
        wink.curve(to: point(0.73, 0.47), controlPoint1: point(0.58, 0.57), controlPoint2: point(0.67, 0.57))
        wink.lineWidth = width * 0.088
        wink.lineCapStyle = .round
        eyes.setStroke()
        wink.stroke()
    }
}
