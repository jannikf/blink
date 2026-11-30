import Cocoa
import CoreImage

enum EditorTool: String, CaseIterable, Identifiable {
    case select, crop, arrow, line, rectangle, ellipse, pen, highlighter, text, counter, blur, pixelate, redact, spotlight

    var id: String { rawValue }

    var name: String {
        switch self {
        case .select: return "Select"
        case .crop: return "Crop"
        case .arrow: return "Arrow"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .pen: return "Pen"
        case .highlighter: return "Highlighter"
        case .text: return "Text"
        case .counter: return "Step"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .redact: return "Redact"
        case .spotlight: return "Spotlight"
        }
    }

    var key: Character {
        switch self {
        case .select: return "v"
        case .crop: return "c"
        case .arrow: return "a"
        case .line: return "l"
        case .rectangle: return "r"
        case .ellipse: return "o"
        case .pen: return "p"
        case .highlighter: return "h"
        case .text: return "t"
        case .counter: return "n"
        case .blur: return "u"
        case .pixelate: return "x"
        case .redact: return "b"
        case .spotlight: return "s"
        }
    }

    var title: String { "\(name) (\(String(key).uppercased()))" }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .arrow: return "arrow.up.right"
        case .line: return "line.diagonal"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .pen: return "scribble.variable"
        case .highlighter: return "highlighter"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .blur: return "drop"
        case .pixelate: return "squareshape.split.3x3"
        case .redact: return "rectangle.fill"
        case .spotlight: return "flashlight.on.fill"
        }
    }

    var usesStroke: Bool { [.arrow, .line, .rectangle, .ellipse, .pen, .highlighter].contains(self) }
    var usesFill: Bool { self == .rectangle || self == .ellipse }
    var usesTextSize: Bool { self == .text || self == .counter }
    var usesColor: Bool { usesStroke || usesTextSize || self == .redact }

    var hint: String? {
        switch self {
        case .select: return "Click an annotation to select it. Drag to move, drag the handles to resize. ⌘D duplicates."
        case .crop: return "Drag to choose the area to keep. Hold Shift for a square."
        case .blur: return "Drag over anything you want to blur."
        case .pixelate: return "Drag over anything you want to pixelate."
        case .redact: return "Drag to black out sensitive information."
        case .spotlight: return "Drag to highlight an area — everything else is dimmed."
        case .counter: return "Click to place numbered steps: 1, 2, 3…"
        default: return nil
        }
    }

    /// Kinds drawn by dragging out a rectangle (resizable by their corners).
    static let rectKinds: Set<Annotation.Kind> = [.rectangle, .ellipse, .blur, .pixelate, .redact, .spotlight]
}

/// One annotation. All geometry is in image pixel coordinates with a top-left origin.
struct Annotation: Identifiable, Equatable {
    enum Kind: Equatable { case arrow, line, rectangle, ellipse, pen, highlighter, text, counter, blur, pixelate, redact, spotlight }

    var id = UUID()
    var kind: Kind
    var points: [CGPoint]
    var color: NSColor
    var lineWidth: CGFloat
    var text = ""
    var fontSize: CGFloat = 32
    var number = 0
    var filled = false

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
            let w = kind == .highlighter ? lineWidth * 3 : lineWidth
            return r.insetBy(dx: -w / 2, dy: -w / 2)
        case .blur, .pixelate, .redact, .spotlight: return rect
        default: return rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
    }

    /// Points the user can drag to reshape the annotation.
    var handles: [CGPoint] {
        if EditorTool.rectKinds.contains(kind) {
            let r = rect
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
        if kind == .line || kind == .arrow { return [start, end] }
        return []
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
            if filled { return rect.insetBy(dx: -tolerance, dy: -tolerance).contains(p) }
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
            && lhs.lineWidth == rhs.lineWidth && lhs.fontSize == rhs.fontSize && lhs.number == rhs.number && lhs.filled == rhs.filled
    }
}

/// Optional frame around the screenshot for sharing: padding with a gradient, rounded corners
/// and a shadow. Sizes are in points.
struct EditorBackground: Equatable {
    var enabled = false
    var style = 0
    var padding: CGFloat = 56
    var cornerRadius: CGFloat = 12
    var shadow = true

    static let styles: [(name: String, colors: [NSColor])] = [
        ("Blink", [NSColor(hex: 0xC6B4FF), NSColor(hex: 0x3B2A5E)]),
        ("Ocean", [NSColor(hex: 0x4FACFE), NSColor(hex: 0x00C6D7)]),
        ("Sunset", [NSColor(hex: 0xFA709A), NSColor(hex: 0xFEE140)]),
        ("Mint", [NSColor(hex: 0xA8F5CC), NSColor(hex: 0x3FA7B5)]),
        ("Graphite", [NSColor(hex: 0x4A4A55), NSColor(hex: 0x17171C)]),
        ("Paper", [NSColor(hex: 0xFAFAFC), NSColor(hex: 0xDEDEE6)]),
    ]
}

enum CropAspect: String, CaseIterable, Identifiable {
    case free = "Free", square = "1:1", fourThree = "4:3", sixteenNine = "16:9"
    var id: String { rawValue }
    var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .square: return 1
        case .fourThree: return 4.0 / 3
        case .sixteenNine: return 16.0 / 9
        }
    }
}

@MainActor
final class EditorDocument: ObservableObject {
    let baseImage: CGImage
    let scale: CGFloat
    private(set) var sourceItem: CaptureItem?

    @Published var annotations: [Annotation] = []
    @Published var crop: CGRect?
    @Published var tool: EditorTool = .arrow {
        didSet { if tool != oldValue && tool != .select { selectedID = nil } }
    }
    @Published var color: NSColor = .systemRed
    @Published var strokeWidth: CGFloat = 4      // points
    @Published var fontSize: CGFloat = 20        // points
    @Published var filled = false
    @Published var cropAspect: CropAspect = .free
    @Published var background = EditorBackground() { didSet { if background != oldValue { isDirty = true } } }
    @Published private(set) var selectedID: UUID?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isDirty = false

    private struct Snapshot { var annotations: [Annotation]; var crop: CGRect? }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private var lastStyleEdit: (id: UUID, time: Date)?

    lazy var pixelatedImage: CGImage? = EditorDocument.filtered(baseImage, "CIPixellate", [kCIInputScaleKey: max(8, 10 * scale)])
    lazy var blurredImage: CGImage? = EditorDocument.filtered(baseImage, "CIGaussianBlur", [kCIInputRadiusKey: 9 * scale])

    init(image: CGImage, scale: CGFloat, item: CaptureItem?) {
        baseImage = image
        self.scale = max(1, scale)
        sourceItem = item
    }

    var imageRect: CGRect { CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height) }
    var visibleRect: CGRect { crop ?? imageRect }
    var lineWidthPixels: CGFloat { strokeWidth * scale }
    var fontSizePixels: CGFloat { fontSize * scale }
    var nextCounterNumber: Int { (annotations.filter { $0.kind == .counter }.map(\.number).max() ?? 0) + 1 }

    var selected: Annotation? { annotations.first { $0.id == selectedID } }

    /// Size of the exported image in pixels (including the background, if any).
    var outputSize: CGSize {
        let pad = background.enabled ? background.padding * scale * 2 : 0
        return CGSize(width: visibleRect.width + pad, height: visibleRect.height + pad)
    }

    // MARK: Selection

    /// Selects an annotation and shows its style in the sidebar, so it can be edited.
    func select(_ id: UUID?) {
        selectedID = id
        guard let a = selected else { return }
        color = a.color
        filled = a.filled
        switch a.kind {
        case .text, .counter: fontSize = a.fontSize / scale
        default: strokeWidth = a.lineWidth / scale
        }
    }

    // MARK: Undo

    func checkpoint() {
        undoStack.append(Snapshot(annotations: annotations, crop: crop))
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack.removeAll()
        isDirty = true
        lastStyleEdit = nil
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
        selectedID = nil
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

    func duplicateSelected() {
        guard var copy = selected else { return }
        copy.id = UUID()
        copy = copy.offset(by: CGVector(dx: 16 * scale, dy: 16 * scale))
        if copy.kind == .counter { copy.number = nextCounterNumber }
        add(copy)
        selectedID = copy.id
    }

    func bringSelectedToFront() {
        guard let i = annotations.firstIndex(where: { $0.id == selectedID }), i < annotations.count - 1 else { return }
        checkpoint()
        annotations.append(annotations.remove(at: i))
    }

    func sendSelectedToBack() {
        guard let i = annotations.firstIndex(where: { $0.id == selectedID }), i > 0 else { return }
        checkpoint()
        annotations.insert(annotations.remove(at: i), at: 0)
    }

    func setCrop(_ rect: CGRect?) {
        checkpoint()
        crop = rect.map { $0.integral.intersection(imageRect) }
    }

    /// Applies the sidebar's color/size/fill to the selected annotation. Repeated changes in
    /// quick succession (dragging a slider) share one undo step.
    func applyStyleToSelection() {
        guard var a = selected else { return }
        if let last = lastStyleEdit, last.id == a.id, Date().timeIntervalSince(last.time) < 1.5 {
            lastStyleEdit = (a.id, Date())
        } else {
            checkpoint()
            lastStyleEdit = (a.id, Date())
        }
        a.color = color
        switch a.kind {
        case .text, .counter: a.fontSize = fontSizePixels
        case .blur, .pixelate, .spotlight: break
        default: a.lineWidth = lineWidthPixels
        }
        if a.kind == .rectangle || a.kind == .ellipse { a.filled = filled }
        replace(a)
    }

    func markSaved(item: CaptureItem?) {
        isDirty = false
        if let item { sourceItem = item }
    }

    // MARK: Export

    func flattened() -> CGImage? {
        guard let content = renderContent() else { return nil }
        return background.enabled ? EditorDocument.compose(content, background: background, scale: scale) : content
    }

    private func renderContent() -> CGImage? {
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
        AnnotationRenderer.drawAll(annotations, in: ctx, document: self)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// The screenshot on a gradient with padding, rounded corners and a shadow.
    static func compose(_ content: CGImage, background: EditorBackground, scale: CGFloat) -> CGImage? {
        let pad = background.padding * scale
        let w = Int((CGFloat(content.width) + pad * 2).rounded()), h = Int((CGFloat(content.height) + pad * 2).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: content.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        drawGradient(EditorBackground.styles[background.style % EditorBackground.styles.count].colors, in: full, ctx: ctx)
        let imageRect = CGRect(x: pad, y: pad, width: CGFloat(content.width), height: CGFloat(content.height))
        let radius = min(background.cornerRadius * scale, imageRect.width / 2, imageRect.height / 2)
        let shape = CGPath(roundedRect: imageRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        // The shadow is cast by the screenshot's own pixels (via a transparency layer), so
        // transparent parts — like the margin around a window capture — show the gradient
        // instead of a black backing.
        ctx.saveGState()
        if background.shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 34 * scale, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(shape)
        ctx.clip()
        ctx.draw(content, in: imageRect)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        return ctx.makeImage()
    }

    static func drawGradient(_ colors: [NSColor], in rect: CGRect, ctx: CGContext) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                        colors: colors.map(\.cgColor) as CFArray, locations: nil) else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func filtered(_ image: CGImage, _ name: String, _ params: [String: Any]) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: name) else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        for (key, value) in params { filter.setValue(value, forKey: key) }
        if name == "CIPixellate" { filter.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey) }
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

    /// Draws everything in order; spotlights are combined into one dimming layer on top.
    static func drawAll(_ annotations: [Annotation], in ctx: CGContext, document: EditorDocument, skipping skip: UUID? = nil) {
        for a in annotations where a.kind != .spotlight && a.id != skip {
            draw(a, in: ctx, document: document)
        }
        let spots = annotations.filter { $0.kind == .spotlight && $0.id != skip && $0.rect.width > 1 && $0.rect.height > 1 }
        guard !spots.isEmpty else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fill(document.imageRect)
        ctx.setBlendMode(.clear)
        for s in spots {
            let r = s.rect
            let radius = min(10 * document.scale, r.width / 2, r.height / 2)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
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
            if a.filled { ctx.fillPath() } else { ctx.strokePath() }

        case .ellipse:
            if a.filled { ctx.fillEllipse(in: a.rect) } else { ctx.strokeEllipse(in: a.rect) }

        case .redact:
            ctx.fill(a.rect)

        case .pixelate, .blur:
            guard let filtered = a.kind == .blur ? document.blurredImage : document.pixelatedImage else { return }
            ctx.clip(to: a.rect)
            drawImage(filtered, in: document.imageRect, ctx: ctx)

        case .spotlight:
            break   // drawn by drawAll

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

    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}
