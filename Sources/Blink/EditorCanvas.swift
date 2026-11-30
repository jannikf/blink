import Cocoa
import Combine

/// Interactive canvas for the annotation editor. Flipped view; converts between view points and
/// image pixels (top-left origin) with a fit-to-view transform.
final class EditorCanvasView: NSView, NSTextFieldDelegate, NSMenuItemValidation {
    let document: EditorDocument
    private var cancellables: Set<AnyCancellable> = []

    private var draft: Annotation?
    private var cropDraft: CGRect?
    private var dragStart: CGPoint?
    private var dragLast: CGPoint?
    private var movedDuringDrag = false

    private var textField: NSTextField?
    private var editingAnnotationID: UUID?
    private var editingOrigin: CGPoint = .zero

    private let padding: CGFloat = 24

    @MainActor
    init(document: EditorDocument) {
        self.document = document
        super.init(frame: .zero)
        document.objectWillChange
            .sink { [weak self] _ in DispatchQueue.main.async { self?.needsDisplay = true } }
            .store(in: &cancellables)
        document.$tool
            .sink { [weak self] _ in DispatchQueue.main.async { self?.commitText(); self?.window?.invalidateCursorRects(for: self!) } }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    @MainActor private var displayRegion: CGRect {
        document.tool == .crop ? document.imageRect : document.visibleRect
    }

    /// view = (image - region.origin) * zoom + offset
    @MainActor private var transform: (zoom: CGFloat, offset: CGPoint) {
        let region = displayRegion
        let availW = max(bounds.width - padding * 2, 50), availH = max(bounds.height - padding * 2, 50)
        let fit = min(availW / region.width, availH / region.height)
        let zoom = min(fit, 1 / document.scale)   // never upscale beyond 1 pt per point
        let size = CGSize(width: region.width * zoom, height: region.height * zoom)
        return (zoom, CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    @MainActor private func toImage(_ p: NSPoint) -> CGPoint {
        let t = transform, region = displayRegion
        return CGPoint(x: (p.x - t.offset.x) / t.zoom + region.minX, y: (p.y - t.offset.y) / t.zoom + region.minY)
    }

    @MainActor private func toView(_ p: CGPoint) -> NSPoint {
        let t = transform, region = displayRegion
        return NSPoint(x: (p.x - region.minX) * t.zoom + t.offset.x, y: (p.y - region.minY) * t.zoom + t.offset.y)
    }

    @MainActor private func toView(_ r: CGRect) -> NSRect {
        let o = toView(r.origin), z = transform.zoom
        return NSRect(x: o.x, y: o.y, width: r.width * z, height: r.height * z)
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
        let imageFrame = NSRect(x: t.offset.x, y: t.offset.y, width: region.width * t.zoom, height: region.height * t.zoom)

        // Drop shadow + checkerboard for transparency (window captures).
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 12, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        NSColor.white.setFill()
        imageFrame.fill()
        ctx.restoreGState()
        drawCheckerboard(in: imageFrame)

        ctx.saveGState()
        ctx.clip(to: imageFrame)
        ctx.translateBy(x: t.offset.x, y: t.offset.y)
        ctx.scaleBy(x: t.zoom, y: t.zoom)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        ctx.interpolationQuality = .high
        AnnotationRenderer.drawImage(document.baseImage, in: document.imageRect, ctx: ctx)
        for a in document.annotations where a.id != editingAnnotationID {
            AnnotationRenderer.draw(a, in: ctx, document: document)
        }
        if let draft { AnnotationRenderer.draw(draft, in: ctx, document: document) }
        ctx.restoreGState()

        // Selection outline.
        if let selected = document.selected {
            let r = toView(selected.bounds).insetBy(dx: -4, dy: -4)
            let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
            path.lineWidth = 1.5
            path.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }

        if document.tool == .crop {
            let cropRect = cropDraft ?? document.crop
            if let cropRect {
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
                let label = "\(Int(cropRect.width)) × \(Int(cropRect.height)) px"
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
                let s = NSAttributedString(string: label, attributes: attrs)
                let bg = NSRect(x: v.minX, y: max(imageFrame.minY, v.minY - 22), width: s.size().width + 10, height: 18)
                NSColor.black.withAlphaComponent(0.7).setFill()
                NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
                s.draw(at: NSPoint(x: bg.minX + 5, y: bg.minY + 2))
            }
        }
    }

    private func drawCheckerboard(in rect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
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
        switch tool {
        case .select: addCursorRect(bounds, cursor: .arrow)
        case .text: addCursorRect(bounds, cursor: .iBeam)
        default: addCursorRect(bounds, cursor: .crosshair)
        }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        MainActor.assumeIsolated { handleMouseDown(event) }
    }

    override func mouseDragged(with event: NSEvent) {
        MainActor.assumeIsolated { handleMouseDragged(event) }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated { handleMouseUp(event) }
    }

    @MainActor private func handleMouseDown(_ event: NSEvent) {
        window?.makeFirstResponder(self)
        var p = toImage(convert(event.locationInWindow, from: nil))
        p.x = min(max(p.x, document.imageRect.minX), document.imageRect.maxX)
        p.y = min(max(p.y, document.imageRect.minY), document.imageRect.maxY)
        dragStart = p
        dragLast = p
        movedDuringDrag = false

        if textField != nil {
            commitText()
            if document.tool == .text { dragStart = nil; return }
        }

        let tolerance = 6 / transform.zoom
        switch document.tool {
        case .select:
            let hit = document.annotations.last { $0.hitTest(p, tolerance: tolerance) }
            document.selectedID = hit?.id
            if let hit, hit.kind == .text, event.clickCount == 2 {
                beginEditing(existing: hit)
                dragStart = nil
            }
        case .text:
            if let hit = document.annotations.last(where: { $0.kind == .text && $0.hitTest(p, tolerance: tolerance) }) {
                beginEditing(existing: hit)
            } else {
                beginEditing(at: p)
            }
            dragStart = nil
        case .counter:
            document.add(Annotation(kind: .counter, points: [p], color: document.color, lineWidth: document.lineWidthPixels,
                                    fontSize: document.fontSizePixels, number: document.nextCounterNumber))
            dragStart = nil
        case .crop:
            cropDraft = CGRect(origin: p, size: .zero)
        default:
            guard let kind = annotationKind(for: document.tool) else { return }
            draft = Annotation(kind: kind, points: [p, p], color: document.color, lineWidth: document.lineWidthPixels)
        }
        needsDisplay = true
    }

    @MainActor private func handleMouseDragged(_ event: NSEvent) {
        guard let start = dragStart else { return }
        var p = toImage(convert(event.locationInWindow, from: nil))
        p.x = min(max(p.x, document.imageRect.minX), document.imageRect.maxX)
        p.y = min(max(p.y, document.imageRect.minY), document.imageRect.maxY)
        let shift = event.modifierFlags.contains(.shift)

        switch document.tool {
        case .select:
            guard let selected = document.selected, let last = dragLast else { break }
            if !movedDuringDrag { document.checkpoint(); movedDuringDrag = true }
            document.replace(selected.offset(by: CGVector(dx: p.x - last.x, dy: p.y - last.y)))
        case .crop:
            cropDraft = constrained(from: start, to: p, square: shift, snapAngle: false).rect
        case .pen, .highlighter:
            draft?.points.append(p)
        default:
            if draft != nil {
                let snap = draft?.kind == .line || draft?.kind == .arrow
                let end = constrained(from: start, to: p, square: shift && !snap, snapAngle: shift && snap).end
                draft?.points = [start, end]
            }
        }
        dragLast = p
        needsDisplay = true
    }

    @MainActor private func handleMouseUp(_ event: NSEvent) {
        defer {
            dragStart = nil
            dragLast = nil
            needsDisplay = true
        }
        if document.tool == .crop, let crop = cropDraft {
            cropDraft = nil
            let clipped = crop.integral.intersection(document.imageRect)
            if !clipped.isNull, clipped.width >= 4, clipped.height >= 4 {
                document.setCrop(clipped)
                document.tool = .select
            }
            return
        }
        guard let finished = draft else { return }
        draft = nil
        let big = finished.kind == .pen || finished.kind == .highlighter
            ? finished.points.count > 1
            : hypot(finished.end.x - finished.start.x, finished.end.y - finished.start.y) > 3
        if big { document.add(finished) }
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
        case .redact: return .redact
        default: return nil
        }
    }

    private func constrained(from start: CGPoint, to p: CGPoint, square: Bool, snapAngle: Bool) -> (end: CGPoint, rect: CGRect) {
        var end = p
        if square {
            let side = max(abs(p.x - start.x), abs(p.y - start.y))
            end = CGPoint(x: start.x + (p.x >= start.x ? side : -side), y: start.y + (p.y >= start.y ? side : -side))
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
        document.selectedID = nil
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
            } else {
                existing.text = text
                document.replace(existing)
            }
            return
        }
        if !text.isEmpty {
            document.add(Annotation(kind: .text, points: [editingOrigin], color: document.color, lineWidth: document.lineWidthPixels,
                                    text: text, fontSize: document.fontSizePixels))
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

    @MainActor private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        switch Int(event.keyCode) {
        case 51, 117: // delete
            document.deleteSelected()
            return true
        case 53: // esc
            if document.selectedID != nil { document.selectedID = nil } else if document.tool == .crop { document.tool = .select }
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
