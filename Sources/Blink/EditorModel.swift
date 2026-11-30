import Cocoa
import CoreImage

enum EditorTool: String, CaseIterable, Identifiable {
    case select, arrow, line, rectangle, ellipse, pen, highlighter, text, counter, pixelate, redact, crop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "Select & Move (V)"
        case .arrow: return "Arrow (A)"
        case .line: return "Line (L)"
        case .rectangle: return "Rectangle (R)"
        case .ellipse: return "Ellipse (O)"
        case .pen: return "Pen (P)"
        case .highlighter: return "Highlighter (H)"
        case .text: return "Text (T)"
        case .counter: return "Numbered Step (N)"
        case .pixelate: return "Pixelate (X)"
        case .redact: return "Redact (B)"
        case .crop: return "Crop (C)"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "scribble"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .pixelate: return "mosaic"
        case .redact: return "rectangle.fill"
        case .crop: return "crop"
        }
    }

    var key: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .line: return "l"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .pen: return "p"
        case .highlighter: return "h"
        case .text: return "t"
        case .counter: return "n"
        case .pixelate: return "x"
        case .redact: return "b"
        case .crop: return "c"
        }
    }
}

/// One annotation. All geometry is in image pixel coordinates with a top-left origin.
struct Annotation: Identifiable, Equatable {
    enum Kind: Equatable { case arrow, line, rectangle, ellipse, pen, highlighter, text, counter, pixelate, redact }

    var id = UUID()
    var kind: Kind
    var points: [CGPoint]
    var color: NSColor
    var lineWidth: CGFloat
    var text = ""
    var fontSize: CGFloat = 32
    var number = 0

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.last ?? .zero }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var counterRadius: CGFloat { fontSize * 0.8 }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: fontSize, weight: .bold), .foregroundColor: color]
    }

    var textSize: CGSize {
        let s = NSAttributedString(string: text.isEmpty ? " " : text, attributes: textAttributes).boundingRect(
            with: CGSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return CGSize(width: ceil(s.width), height: ceil(s.height))
    }

    /// Bounding box used for selection.
    var bounds: CGRect {
        switch kind {
        case .text: return CGRect(origin: start, size: textSize)
        case .counter: return CGRect(x: start.x - counterRadius, y: start.y - counterRadius, width: counterRadius * 2, height: counterRadius * 2)
        case .pen, .highlighter:
            let xs = points.map(\.x), ys = points.map(\.y)
            let r = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
            return r.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        default: return rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
    }

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .line, .arrow:
            return Annotation.distance(p, start, end) <= lineWidth / 2 + tolerance
        case .pen, .highlighter:
            let width = kind == .highlighter ? lineWidth * 3 : lineWidth
            return zip(points, points.dropFirst()).contains { Annotation.distance(p, $0, $1) <= width / 2 + tolerance }
                || (points.count == 1 && hypot(p.x - start.x, p.y - start.y) <= width / 2 + tolerance)
        case .rectangle, .ellipse:
            // Hollow shapes: hit near the outline (or anywhere inside if small).
            let outer = rect.insetBy(dx: -(lineWidth / 2 + tolerance), dy: -(lineWidth / 2 + tolerance))
            let inner = rect.insetBy(dx: lineWidth / 2 + tolerance, dy: lineWidth / 2 + tolerance)
            return outer.contains(p) && (inner.width < tolerance * 4 || inner.height < tolerance * 4 || !inner.contains(p))
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    func offset(by d: CGVector) -> Annotation {
        var copy = self
        copy.points = points.map { CGPoint(x: $0.x + d.dx, y: $0.y + d.dy) }
        return copy
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSq = dx * dx + dy * dy
        guard lengthSq > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func == (lhs: Annotation, rhs: Annotation) -> Bool {
        lhs.id == rhs.id && lhs.points == rhs.points && lhs.text == rhs.text && lhs.color == rhs.color
            && lhs.lineWidth == rhs.lineWidth && lhs.fontSize == rhs.fontSize && lhs.number == rhs.number
    }
}

@MainActor
final class EditorDocument: ObservableObject {
    let baseImage: CGImage
    let scale: CGFloat
    private(set) var sourceItem: CaptureItem?

    @Published var annotations: [Annotation] = []
    @Published var crop: CGRect?
    @Published var tool: EditorTool = .arrow { didSet { if tool != .select { selectedID = nil } } }
    @Published var color: NSColor = .systemRed
    @Published var strokeWidth: CGFloat = 4     // points
    @Published var selectedID: UUID?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isDirty = false

    private struct Snapshot { var annotations: [Annotation]; var crop: CGRect? }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    lazy var pixelatedImage: CGImage? = EditorDocument.makePixelated(baseImage, blockSize: max(8, 10 * scale))

    init(image: CGImage, scale: CGFloat, item: CaptureItem?) {
        baseImage = image
        self.scale = max(1, scale)
        sourceItem = item
    }

    var imageRect: CGRect { CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height) }
    var visibleRect: CGRect { crop ?? imageRect }
    var lineWidthPixels: CGFloat { strokeWidth * scale }
    var fontSizePixels: CGFloat { (12 + strokeWidth * 3) * scale }
    var nextCounterNumber: Int { (annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1 }

    var selected: Annotation? { annotations.first { $0.id == selectedID } }

    // MARK: Undo

    func checkpoint() {
        undoStack.append(Snapshot(annotations: annotations, crop: crop))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        isDirty = true
        refreshUndoFlags()
    }

    func undo() {
        guard let last = undoStack.popLast() else { return }
        redoStack.append(Snapshot(annotations: annotations, crop: crop))
        annotations = last.annotations
        crop = last.crop
        selectedID = nil
        isDirty = true
        refreshUndoFlags()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(Snapshot(annotations: annotations, crop: crop))
        annotations = next.annotations
        crop = next.crop
        isDirty = true
        refreshUndoFlags()
    }

    private func refreshUndoFlags() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    // MARK: Editing

    func add(_ annotation: Annotation) {
        checkpoint()
        annotations.append(annotation)
    }

    func replace(_ annotation: Annotation) {
        guard let i = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        annotations[i] = annotation
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        checkpoint()
        annotations.removeAll { $0.id == id }
        selectedID = nil
    }

    func setCrop(_ rect: CGRect?) {
        checkpoint()
        crop = rect.map { $0.integral.intersection(imageRect) }
    }

    /// Applies the current color/width to the selected annotation.
    func applyStyleToSelection() {
        guard var a = selected else { return }
        checkpoint()
        a.color = color
        if a.kind != .text && a.kind != .counter { a.lineWidth = lineWidthPixels } else { a.fontSize = fontSizePixels }
        replace(a)
    }

    func markSaved(item: CaptureItem?) {
        isDirty = false
        if let item { sourceItem = item }
    }

    // MARK: Export

    func flattened() -> CGImage? {
        let rect = visibleRect
        let width = Int(rect.width), height = Int(rect.height)
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: baseImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Flip to a top-left origin and shift so the crop starts at 0,0.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -rect.minX, y: -rect.minY)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        AnnotationRenderer.drawImage(baseImage, in: imageRect, ctx: ctx)
        for a in annotations { AnnotationRenderer.draw(a, in: ctx, document: self) }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func makePixelated(_ image: CGImage, blockSize: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(blockSize, forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return CIContext(options: nil).createCGImage(output, from: input.extent)
    }
}

/// Draws annotations into a context whose user space is image pixels with a top-left origin.
@MainActor
enum AnnotationRenderer {
    static func drawImage(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    static func draw(_ a: Annotation, in ctx: CGContext, document: EditorDocument) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.setLineWidth(a.lineWidth)

        switch a.kind {
        case .line:
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()

        case .arrow:
            drawArrow(a, ctx: ctx)

        case .rectangle:
            let r = a.rect
            let radius = min(a.lineWidth, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.strokeEllipse(in: a.rect)

        case .redact:
            ctx.fill(a.rect)

        case .pixelate:
            guard let pixelated = document.pixelatedImage else { return }
            ctx.clip(to: a.rect)
            drawImage(pixelated, in: document.imageRect, ctx: ctx)

        case .pen, .highlighter:
            if a.kind == .highlighter {
                ctx.setBlendMode(.multiply)
                ctx.setStrokeColor(a.color.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(a.lineWidth * 3)
                ctx.setLineCap(.square)
            }
            ctx.addPath(smoothPath(a.points))
            ctx.strokePath()

        case .text:
            guard !a.text.isEmpty else { return }
            let outline = a.color.isDark ? NSColor.white : NSColor.black
            var outlineAttrs = a.textAttributes
            outlineAttrs[.strokeColor] = outline.withAlphaComponent(0.9)
            outlineAttrs[.strokeWidth] = 12.0
            let rect = CGRect(origin: a.start, size: a.textSize)
            NSAttributedString(string: a.text, attributes: outlineAttrs).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            NSAttributedString(string: a.text, attributes: a.textAttributes).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])

        case .counter:
            let r = a.counterRadius
            let circle = CGRect(x: a.start.x - r, y: a.start.y - r, width: r * 2, height: r * 2)
            ctx.setShadow(offset: .zero, blur: r * 0.3, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(max(2, r * 0.12))
            ctx.strokeEllipse(in: circle.insetBy(dx: r * 0.06, dy: r * 0.06))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: r * 1.1, weight: .bold),
                .foregroundColor: a.color.isDark ? NSColor.white : NSColor.black,
            ]
            let s = NSAttributedString(string: "\(a.number)", attributes: attrs)
            let size = s.size()
            s.draw(at: CGPoint(x: a.start.x - size.width / 2, y: a.start.y - size.height / 2))
        }
    }

    private static func drawArrow(_ a: Annotation, ctx: CGContext) {
        let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let angle = atan2(dy, dx)
        let headLength = min(max(a.lineWidth * 4.5, 14), length * 0.6)
        let headAngle: CGFloat = .pi / 7
        let base = CGPoint(x: a.end.x - cos(angle) * headLength * 0.8, y: a.end.y - sin(angle) * headLength * 0.8)

        ctx.move(to: a.start)
        ctx.addLine(to: base)
        ctx.strokePath()

        let left = CGPoint(x: a.end.x - headLength * cos(angle - headAngle), y: a.end.y - headLength * sin(angle - headAngle))
        let right = CGPoint(x: a.end.x - headLength * cos(angle + headAngle), y: a.end.y - headLength * sin(angle + headAngle))
        ctx.move(to: a.end)
        ctx.addLine(to: left)
        ctx.addLine(to: right)
        ctx.closePath()
        ctx.fillPath()
    }

    private static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: first)
            return path
        }
        for i in 1..<points.count {
            let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
            path.addQuadCurve(to: mid, control: points[i - 1])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}

extension NSColor {
    var isDark: Bool {
        guard let c = usingColorSpace(.sRGB) else { return true }
        return (0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent) < 0.6
    }
}
