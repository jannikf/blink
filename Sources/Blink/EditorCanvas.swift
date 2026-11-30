import Cocoa
import Combine

/// Zoom level shown in the editor's zoom control.
@MainActor
final class CanvasZoomState: ObservableObject {
    @Published var percent = 100
    @Published var isFit = true
}

/// Interactive canvas for the annotation editor. Flipped view; converts between view points and
/// image pixels (top-left origin). Fits the image by default; pinch, ⌘-scroll or the zoom control
/// zoom in, after which scrolling (or Space-drag) pans.
final class EditorCanvasView: NSView, NSTextFieldDelegate, NSMenuItemValidation {
    let document: EditorDocument
    let zoomState: CanvasZoomState
    private var cancellables: Set<AnyCancellable> = []

    private enum Drag {
        case none
        case drawing(start: CGPoint)
        case moving(last: CGPoint, moved: Bool)
        case resizing(handle: Int, moved: Bool)
        case cropping(start: CGPoint)
        case panning(last: NSPoint)
    }
    private var drag: Drag = .none
    private var draft: Annotation?
    private var cropDraft: CGRect?
    private var spaceHeld = false

    private var textField: NSTextField?
    private var editingAnnotationID: UUID?
    private var editingOrigin: CGPoint = .zero

    /// nil = fit to the view. Otherwise view points per image pixel.
    private var userZoom: CGFloat?
    private var pan = CGPoint.zero
    private let padding: CGFloat = 28
    private let handleRadius: CGFloat = 5

    @MainActor
    init(document: EditorDocument) {
        self.document = document
        self.zoomState = CanvasZoomState()
        super.init(frame: .zero)
        document.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.needsDisplay = true; self?.publishZoom() } }
            .store(in: &cancellables)
        document.$tool
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.commitText()
                    self.window?.invalidateCursorRects(for: self)
                }
            }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        MainActor.assumeIsolated { publishZoom() }
    }

    // MARK: Geometry

    @MainActor private var displayRegion: CGRect {
        document.tool == .crop ? document.imageRect : document.visibleRect
    }

    /// Background padding in image pixels (not shown while cropping).
    @MainActor private var backgroundPadding: CGFloat {
        document.background.enabled && document.tool != .crop ? document.background.padding * document.scale : 0
    }

    @MainActor private var fitZoom: CGFloat {
        let region = displayRegion, pad = backgroundPadding
        let availW = max(bounds.width - padding * 2, 50), availH = max(bounds.height - padding * 2, 50)
        let fit = min(availW / (region.width + pad * 2), availH / (region.height + pad * 2))
        return min(fit, 1 / document.scale)   // never upscale beyond 1 pt per point when fitting
    }

    /// view = (image - region.origin) * zoom + origin
    @MainActor private var transform: (zoom: CGFloat, origin: CGPoint) {
        let region = displayRegion, pad = backgroundPadding
        let zoom = userZoom ?? fitZoom
        let box = CGSize(width: (region.width + pad * 2) * zoom, height: (region.height + pad * 2) * zoom)
        let centered = CGPoint(x: (bounds.width - box.width) / 2, y: (bounds.height - box.height) / 2)
        let shift = userZoom == nil ? .zero : pan
        return (zoom, CGPoint(x: centered.x + shift.x + pad * zoom, y: centered.y + shift.y + pad * zoom))
    }

    @MainActor private func toImage(_ p: NSPoint) -> CGPoint {
        let t = transform, region = displayRegion
        return CGPoint(x: (p.x - t.origin.x) / t.zoom + region.minX, y: (p.y - t.origin.y) / t.zoom + region.minY)
    }

    @MainActor private func toView(_ p: CGPoint) -> NSPoint {
        let t = transform, region = displayRegion
        return NSPoint(x: (p.x - region.minX) * t.zoom + t.origin.x, y: (p.y - region.minY) * t.zoom + t.origin.y)
    }

    @MainActor private func toView(_ r: CGRect) -> NSRect {
        let o = toView(r.origin), z = transform.zoom
        return NSRect(x: o.x, y: o.y, width: r.width * z, height: r.height * z)
    }

    @MainActor private func clampToImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, document.imageRect.minX), document.imageRect.maxX),
                y: min(max(p.y, document.imageRect.minY), document.imageRect.maxY))
    }

    // MARK: Zoom

    @MainActor private func publishZoom() {
        let percent = Int((transform.zoom * document.scale * 100).rounded())
        if zoomState.percent != percent { zoomState.percent = percent }
        if zoomState.isFit != (userZoom == nil) { zoomState.isFit = userZoom == nil }
    }

    /// Zooms so the image point under `anchor` (view coordinates) stays put.
    @MainActor func setZoom(_ newZoom: CGFloat, anchor: NSPoint? = nil) {
        let anchor = anchor ?? NSPoint(x: bounds.midX, y: bounds.midY)
        let imagePoint = toImage(anchor)
        let limits = (min: 0.05 / document.scale, max: 8 / document.scale)
        if userZoom == nil { pan = .zero }
        userZoom = min(max(newZoom, limits.min), limits.max)
        let after = toView(imagePoint)
        pan.x += anchor.x - after.x
        pan.y += anchor.y - after.y
        needsDisplay = true
        publishZoom()
    }

    @MainActor func zoomIn() { setZoom(transform.zoom * 1.25) }
    @MainActor func zoomOut() { setZoom(transform.zoom / 1.25) }
    @MainActor func zoomToActualSize() { setZoom(1 / document.scale) }
    @MainActor func zoomToFit() {
        userZoom = nil
        pan = .zero
        needsDisplay = true
        publishZoom()
    }

    override func magnify(with event: NSEvent) {
        MainActor.assumeIsolated {
            setZoom(transform.zoom * (1 + event.magnification), anchor: convert(event.locationInWindow, from: nil))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        MainActor.assumeIsolated {
            if event.modifierFlags.contains(.command) {
                // ⌘-scroll zooms; ignore momentum so a flick doesn't keep zooming.
                guard event.momentumPhase == [] else { return }
                let delta = max(-0.15, min(0.15, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.08)))
                setZoom(transform.zoom * (1 + delta), anchor: convert(event.locationInWindow, from: nil))
            } else if userZoom != nil {
                let factor: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
                pan.x += event.scrollingDeltaX * factor
                pan.y += event.scrollingDeltaY * factor
                needsDisplay = true
            }
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        MainActor.assumeIsolated { drawCanvas() }
    }

    @MainActor private func drawCanvas() {
        NSColor.underPageBackgroundColor.setFill()
        bounds.fill()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let t = transform, region = displayRegion
        let imageFrame = NSRect(x: t.origin.x, y: t.origin.y, width: region.width * t.zoom, height: region.height * t.zoom)
        let pad = backgroundPadding * t.zoom
        let background = document.background
        let radius = pad > 0 ? min(background.cornerRadius * document.scale * t.zoom, imageFrame.width / 2, imageFrame.height / 2) : 0
        let imageShape = CGPath(roundedRect: imageFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)

        /// The screenshot and its annotations, in image coordinates.
        func drawContent() {
            ctx.saveGState()
            ctx.translateBy(x: t.origin.x, y: t.origin.y)
            ctx.scaleBy(x: t.zoom, y: t.zoom)
            ctx.translateBy(x: -region.minX, y: -region.minY)
            ctx.interpolationQuality = t.zoom * document.scale > 2 ? .none : .high
            AnnotationRenderer.drawImage(document.baseImage, in: document.imageRect, ctx: ctx)
            var shown = document.annotations
            if let draft { shown.append(draft) }
            AnnotationRenderer.drawAll(shown, in: ctx, document: document, skipping: editingAnnotationID)
            ctx.restoreGState()
        }

        if pad > 0 {
            let box = imageFrame.insetBy(dx: -pad, dy: -pad)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 12, color: NSColor.black.withAlphaComponent(0.3).cgColor)
            NSColor.black.setFill()
            box.fill()
            ctx.restoreGState()
            // Flipped view: draw the gradient bottom-left → top-right like the export.
            ctx.saveGState()
            ctx.translateBy(x: 0, y: box.minY + box.maxY)
            ctx.scaleBy(x: 1, y: -1)
            EditorDocument.drawGradient(EditorBackground.styles[background.style % EditorBackground.styles.count].colors, in: box, ctx: ctx)
            ctx.restoreGState()
            // Same as the export: no checkerboard, the shadow is cast by the screenshot's own
            // pixels, and transparent parts show the background.
            ctx.saveGState()
            if background.shadow {
                // Shadow offsets are in unflipped base space: negative = downwards.
                ctx.setShadow(offset: CGSize(width: 0, height: -10 * document.scale * t.zoom), blur: 34 * document.scale * t.zoom,
                              color: NSColor.black.withAlphaComponent(0.38).cgColor)
            }
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.addPath(imageShape)
            ctx.clip()
            drawContent()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        } else {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 12, color: NSColor.black.withAlphaComponent(0.35).cgColor)
            NSColor.white.setFill()
            imageFrame.fill()
            ctx.restoreGState()
            ctx.saveGState()
            ctx.addPath(imageShape)
            ctx.clip()
            drawCheckerboard(in: imageFrame)
            drawContent()
            ctx.restoreGState()
        }

        drawSelection()
        if document.tool == .crop { drawCrop(imageFrame: imageFrame) }
    }

    @MainActor private func drawSelection() {
        guard let selected = document.selected, textField == nil else { return }
        let r = toView(selected.bounds).insetBy(dx: -4, dy: -4)
        let handles = selected.handles
        if handles.isEmpty || selected.kind == .line || selected.kind == .arrow {
            let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
            path.lineWidth = 1.5
            path.setLineDash([5, 3], count: 2, phase: 0)
            BlinkLogo.lavender.setStroke()
            path.stroke()
        }
        for h in handles {
            let c = toView(h)
            let dot = NSBezierPath(ovalIn: NSRect(x: c.x - handleRadius, y: c.y - handleRadius, width: handleRadius * 2, height: handleRadius * 2))
            NSColor.white.setFill()
            dot.fill()
            dot.lineWidth = 1.5
            NSColor(hex: 0x613BB3).setStroke()
            dot.stroke()
        }
    }

    @MainActor private func drawCrop(imageFrame: NSRect) {
        guard let cropRect = cropDraft ?? document.crop else { return }
        let v = toView(cropRect)
        let dim = NSBezierPath(rect: imageFrame)
        dim.append(NSBezierPath(rect: v))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.5).setFill()
        dim.fill()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: v)
        border.lineWidth = 1.5
        border.stroke()
        // Rule of thirds while dragging.
        if cropDraft != nil {
            let thirds = NSBezierPath()
            for i in 1...2 {
                let x = v.minX + v.width * CGFloat(i) / 3, y = v.minY + v.height * CGFloat(i) / 3
                thirds.move(to: NSPoint(x: x, y: v.minY)); thirds.line(to: NSPoint(x: x, y: v.maxY))
                thirds.move(to: NSPoint(x: v.minX, y: y)); thirds.line(to: NSPoint(x: v.maxX, y: y))
            }
            NSColor.white.withAlphaComponent(0.4).setStroke()
            thirds.lineWidth = 0.75
            thirds.stroke()
        }
        let label = "\(Int(cropRect.width)) × \(Int(cropRect.height)) px"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: label, attributes: attrs)
        let bg = NSRect(x: v.minX, y: max(imageFrame.minY, v.minY - 22), width: s.size().width + 10, height: 18)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        s.draw(at: NSPoint(x: bg.minX + 5, y: bg.minY + 2))
    }

    private func drawCheckerboard(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        NSColor.white.setFill()
        rect.fill()
        NSColor(white: 0.92, alpha: 1).setFill()
        let size: CGFloat = 8
        var y = rect.minY
        var row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : size)
            while x < rect.maxX {
                NSRect(x: x, y: y, width: size, height: size).fill()
                x += size * 2
            }
            y += size
            row += 1
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func resetCursorRects() {
        let tool = MainActor.assumeIsolated { document.tool }
        if spaceHeld { addCursorRect(bounds, cursor: .openHand); return }
        switch tool {
        case .select: addCursorRect(bounds, cursor: .arrow)
        case .text: addCursorRect(bounds, cursor: .iBeam)
        default: addCursorRect(bounds, cursor: .crosshair)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) { MainActor.assumeIsolated { handleMouseDown(event) } }
    override func mouseDragged(with event: NSEvent) { MainActor.assumeIsolated { handleMouseDragged(event) } }
    override func mouseUp(with event: NSEvent) { MainActor.assumeIsolated { handleMouseUp(event) } }

    @MainActor private func handleHit(_ viewPoint: NSPoint) -> Int? {
        guard let selected = document.selected else { return nil }
        return selected.handles.firstIndex { h in
            let c = toView(h)
            return hypot(c.x - viewPoint.x, c.y - viewPoint.y) <= handleRadius + 4
        }
    }

    @MainActor private func handleMouseDown(_ event: NSEvent) {
        window?.makeFirstResponder(self)
        let viewPoint = convert(event.locationInWindow, from: nil)
        if spaceHeld || event.buttonNumber == 2 {
            drag = .panning(last: viewPoint)
            NSCursor.closedHand.set()
            return
        }
        let raw = toImage(viewPoint)
        let p = clampToImage(raw)

        if textField != nil {
            commitText()
            if document.tool == .text { return }
        }

        let tolerance = 6 / transform.zoom
        // Handles and the selected annotation itself can be dragged with any tool.
        if let handle = handleHit(viewPoint), document.tool != .crop {
            drag = .resizing(handle: handle, moved: false)
            return
        }
        if let selected = document.selected, document.tool != .crop, document.tool != .text,
           selected.hitTest(raw, tolerance: tolerance) {
            drag = .moving(last: p, moved: false)
            return
        }

        switch document.tool {
        case .select:
            let hit = document.annotations.last { $0.hitTest(raw, tolerance: tolerance) }
            document.select(hit?.id)
            if let hit, hit.kind == .text, event.clickCount == 2 {
                beginEditing(existing: hit)
            } else if hit != nil {
                drag = .moving(last: p, moved: false)
            }
        case .text:
            if let hit = document.annotations.last(where: { $0.kind == .text && $0.hitTest(raw, tolerance: tolerance) }) {
                beginEditing(existing: hit)
            } else {
                beginEditing(at: p)
            }
        case .counter:
            let a = Annotation(kind: .counter, points: [p], color: document.color, lineWidth: document.lineWidthPixels,
                               fontSize: document.fontSizePixels, number: document.nextCounterNumber)
            document.add(a)
            document.select(a.id)
        case .crop:
            cropDraft = CGRect(origin: p, size: .zero)
            drag = .cropping(start: p)
        default:
            guard let kind = annotationKind(for: document.tool) else { return }
            document.select(nil)
            draft = Annotation(kind: kind, points: [p, p], color: document.color, lineWidth: document.lineWidthPixels,
                               filled: document.tool.usesFill && document.filled)
            drag = .drawing(start: p)
        }
        needsDisplay = true
    }

    @MainActor private func handleMouseDragged(_ event: NSEvent) {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let p = clampToImage(toImage(viewPoint))
        let shift = event.modifierFlags.contains(.shift)

        switch drag {
        case .none:
            return
        case .panning(let last):
            if userZoom == nil { userZoom = transform.zoom; pan = .zero }
            pan.x += viewPoint.x - last.x
            pan.y += viewPoint.y - last.y
            drag = .panning(last: viewPoint)
            publishZoom()
        case .moving(let last, let moved):
            guard let selected = document.selected else { return }
            if !moved { document.checkpoint() }
            document.replace(selected.offset(by: CGVector(dx: p.x - last.x, dy: p.y - last.y)))
            drag = .moving(last: p, moved: true)
        case .resizing(let handle, let moved):
            guard var a = document.selected else { return }
            if !moved { document.checkpoint() }
            if EditorTool.rectKinds.contains(a.kind) {
                let corners = a.handles
                let fixed = corners[(handle + 2) % 4]
                a.points = [fixed, constrained(from: fixed, to: p, square: shift, snapAngle: false, aspect: nil).end]
            } else {
                let other = handle == 0 ? a.end : a.start
                let end = constrained(from: other, to: p, square: false, snapAngle: shift, aspect: nil).end
                a.points = handle == 0 ? [end, a.end] : [a.start, end]
            }
            document.replace(a)
            drag = .resizing(handle: handle, moved: true)
        case .cropping(let start):
            cropDraft = constrained(from: start, to: p, square: shift, snapAngle: false, aspect: document.cropAspect.ratio).rect
        case .drawing(let start):
            guard var d = draft else { return }
            if d.kind == .pen || d.kind == .highlighter {
                d.points.append(p)
            } else {
                let snap = d.kind == .line || d.kind == .arrow
                d.points = [start, constrained(from: start, to: p, square: shift && !snap, snapAngle: shift && snap, aspect: nil).end]
            }
            draft = d
        }
        needsDisplay = true
    }

    @MainActor private func handleMouseUp(_ event: NSEvent) {
        defer {
            drag = .none
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
        switch drag {
        case .cropping:
            guard let crop = cropDraft else { return }
            cropDraft = nil
            let clipped = crop.integral.intersection(document.imageRect)
            if !clipped.isNull, clipped.width >= 4, clipped.height >= 4 {
                document.setCrop(clipped)
                document.tool = .select
            }
        case .drawing:
            guard let finished = draft else { return }
            draft = nil
            let big = finished.kind == .pen || finished.kind == .highlighter
                ? finished.points.count > 1
                : hypot(finished.end.x - finished.start.x, finished.end.y - finished.start.y) > 3
            if big {
                document.add(finished)
                // Keep the new annotation selected so its style can be tweaked right away.
                document.select(finished.id)
            }
        default:
            break
        }
    }

    private func annotationKind(for tool: EditorTool) -> Annotation.Kind? {
        switch tool {
        case .arrow: return .arrow
        case .line: return .line
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .pen: return .pen
        case .highlighter: return .highlighter
        case .pixelate: return .pixelate
        case .blur: return .blur
        case .redact: return .redact
        case .spotlight: return .spotlight
        default: return nil
        }
    }

    private func constrained(from start: CGPoint, to p: CGPoint, square: Bool, snapAngle: Bool, aspect: CGFloat?) -> (end: CGPoint, rect: CGRect) {
        var end = p
        if let ratio = aspect ?? (square ? 1 : nil) {
            let w = abs(p.x - start.x), h = abs(p.y - start.y)
            let width = max(w, h * ratio), height = width / ratio
            end = CGPoint(x: start.x + (p.x >= start.x ? width : -width), y: start.y + (p.y >= start.y ? height : -height))
        } else if snapAngle {
            let angle = atan2(p.y - start.y, p.x - start.x)
            let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
            let length = hypot(p.x - start.x, p.y - start.y)
            end = CGPoint(x: start.x + cos(snapped) * length, y: start.y + sin(snapped) * length)
        }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        return (end, rect)
    }

    // MARK: Text editing

    @MainActor private func beginEditing(at p: CGPoint) {
        editingAnnotationID = nil
        editingOrigin = p
        showTextField(text: "", color: document.color, fontSize: document.fontSizePixels)
    }

    @MainActor private func beginEditing(existing a: Annotation) {
        editingAnnotationID = a.id
        editingOrigin = a.start
        document.select(a.id)
        showTextField(text: a.text, color: a.color, fontSize: a.fontSize)
    }

    @MainActor private func showTextField(text: String, color: NSColor, fontSize: CGFloat) {
        let field = NSTextField(string: text)
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.85)
        field.focusRingType = .none
        field.font = .systemFont(ofSize: max(fontSize * transform.zoom, 9), weight: .bold)
        field.textColor = color
        field.delegate = self
        field.placeholderString = "Type text"
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        let origin = toView(editingOrigin)
        field.frame = NSRect(x: origin.x, y: origin.y, width: max(200, bounds.maxX - origin.x - 10), height: (field.font?.boundingRectForFont.height ?? 20) + 4)
        addSubview(field)
        textField = field
        window?.makeFirstResponder(field)
        needsDisplay = true
    }

    @MainActor func commitText() {
        guard let field = textField else { return }
        let text = field.stringValue
        textField = nil
        field.delegate = nil
        field.removeFromSuperview()
        defer {
            editingAnnotationID = nil
            needsDisplay = true
            window?.makeFirstResponder(self)
        }
        if let id = editingAnnotationID {
            // The label may have been removed meanwhile (e.g. Undo while typing) — don't resurrect it.
            guard var existing = document.annotations.first(where: { $0.id == id }) else { return }
            document.checkpoint()
            if text.isEmpty {
                document.annotations.removeAll { $0.id == id }
                document.select(nil)
            } else {
                existing.text = text
                document.replace(existing)
            }
            return
        }
        if !text.isEmpty {
            let a = Annotation(kind: .text, points: [editingOrigin], color: document.color, lineWidth: document.lineWidthPixels,
                               text: text, fontSize: document.fontSizePixels)
            document.add(a)
            document.select(a.id)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            MainActor.assumeIsolated { commitText() }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            MainActor.assumeIsolated {
                textField?.stringValue = editingAnnotationID.flatMap { id in document.annotations.first { $0.id == id }?.text } ?? ""
                commitText()
            }
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        MainActor.assumeIsolated { commitText() }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let handled = MainActor.assumeIsolated { handleKey(event) }
        if !handled { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, spaceHeld {
            spaceHeld = false
            window?.invalidateCursorRects(for: self)
        } else {
            super.keyUp(with: event)
        }
    }

    @MainActor private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        switch Int(event.keyCode) {
        case 49: // space: hold to pan
            if !spaceHeld {
                spaceHeld = true
                window?.invalidateCursorRects(for: self)
            }
            return true
        case 51, 117: // delete
            document.deleteSelected()
            return true
        case 53: // esc
            if document.selectedID != nil { document.select(nil) } else if document.tool == .crop { document.tool = .select }
            return true
        case 123, 124, 125, 126: // arrows nudge selection
            guard let selected = document.selected else { return false }
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let d: CGVector = [123: CGVector(dx: -step, dy: 0), 124: CGVector(dx: step, dy: 0),
                               125: CGVector(dx: 0, dy: step), 126: CGVector(dx: 0, dy: -step)][Int(event.keyCode)]!
            document.checkpoint()
            document.replace(selected.offset(by: CGVector(dx: d.dx * document.scale, dy: d.dy * document.scale)))
            return true
        default:
            break
        }
        guard flags.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first,
              let tool = EditorTool.allCases.first(where: { $0.key == ch }) else { return false }
        document.tool = tool
        return true
    }

    @objc func undo(_ sender: Any?) { MainActor.assumeIsolated { document.undo() } }
    @objc func redo(_ sender: Any?) { MainActor.assumeIsolated { document.redo() } }
    @objc func delete(_ sender: Any?) { MainActor.assumeIsolated { document.deleteSelected() } }

    @objc func copy(_ sender: Any?) {
        MainActor.assumeIsolated {
            if let image = document.flattened() {
                OutputManager.shared.copyImage(image, scale: document.scale)
                Notifier.showToast("Copied to clipboard", symbol: "doc.on.clipboard")
            }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        MainActor.assumeIsolated {
            switch item.action {
            case #selector(undo(_:)): return document.canUndo
            case #selector(redo(_:)): return document.canRedo
            case #selector(delete(_:)): return document.selectedID != nil
            default: return true
            }
        }
    }
}
