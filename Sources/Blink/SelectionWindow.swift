import Cocoa

/// Full-screen, borderless, non-activating panel used for all capture overlays.
/// A non-activating panel can become key (and therefore receive Esc) without activating
/// the app, which is unreliable for menu-bar apps since macOS 14.
final class OverlayPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    var onKeyUp: ((NSEvent) -> Void)?

    convenience init(screen: NSScreen) { self.init(frame: screen.frame) }

    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        hidesOnDeactivate = false
        isMovable = false
        acceptsMouseMovedEvents = true
        worksWhenModal = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }

    override func keyUp(with event: NSEvent) {
        onKeyUp?(event)
    }

    override func cancelOperation(_ sender: Any?) {
        _ = onKeyDown?(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                        windowNumber: windowNumber, context: nil, characters: "\u{1b}",
                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
    }
}

// MARK: - Area selection

@MainActor
final class AreaSelectionSession {
    enum Result {
        case cancelled
        case area(NSRect, DisplaySnapshot)          // Cocoa global rect
        case wholeScreen(DisplaySnapshot)
    }

    private let snapshots: [DisplaySnapshot]
    private let hint: String
    private let allowClickForWholeScreen: Bool
    private var completion: ((Result) -> Void)?
    private var panels: [OverlayPanel] = []
    private(set) var spaceHeld = false
    private var views: [AreaSelectionView] = []

    init(snapshots: [DisplaySnapshot], hint: String, allowClickForWholeScreen: Bool = false,
         completion: @escaping (Result) -> Void) {
        self.snapshots = snapshots
        self.hint = hint
        self.allowClickForWholeScreen = allowClickForWholeScreen
        self.completion = completion
    }

    func begin() {
        let mouseScreen = NSScreen.withMouse
        for snapshot in snapshots {
            let panel = OverlayPanel(screen: snapshot.screen)
            let view = AreaSelectionView(snapshot: snapshot, session: self, hint: hint)
            view.frame = NSRect(origin: .zero, size: snapshot.frame.size)
            panel.contentView = view
            panel.onKeyDown = { [weak self] event in self?.handleKeyDown(event) ?? false }
            panel.onKeyUp = { [weak self] event in self?.handleKeyUp(event) }
            panels.append(panel)
            views.append(view)
            panel.orderFrontRegardless()
            if snapshot.screen == mouseScreen { panel.makeKey() }
        }
        if !panels.contains(where: \.isKeyWindow) { panels.first?.makeKey() }
        NSCursor.crosshair.set()
    }

    func makeKey(_ panel: NSWindow?) {
        guard let panel, !panel.isKeyWindow else { return }
        panel.makeKey()
    }

    func selectionChanged(in view: AreaSelectionView) {
        // Only one display may hold a selection at a time.
        for other in views where other !== view && other.hasSelection { other.clearSelection() }
    }

    func complete(rect localRect: NSRect, in view: AreaSelectionView) {
        let global = localRect.offsetBy(dx: view.snapshot.frame.minX, dy: view.snapshot.frame.minY)
        finish(.area(global, view.snapshot))
    }

    func clicked(in view: AreaSelectionView) -> Bool {
        guard allowClickForWholeScreen else { return false }
        finish(.wholeScreen(view.snapshot))
        return true
    }

    func cancel() { finish(.cancelled) }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case 53: cancel(); return true                 // Esc
        case 49: spaceHeld = true; return true         // Space
        default: return false
        }
    }

    private func handleKeyUp(_ event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false }
    }

    private func finish(_ result: Result) {
        guard let completion else { return }  // finish exactly once
        self.completion = nil
        for panel in panels {
            panel.onKeyDown = nil
            panel.onKeyUp = nil
            panel.orderOut(nil)
        }
        NSCursor.arrow.set()
        // Hand over on the next run-loop turn so the overlay is fully gone first.
        DispatchQueue.main.async {
            completion(result)
            self.panels.removeAll()
            self.views.removeAll()
        }
    }
}

final class AreaSelectionView: NSView {
    let snapshot: DisplaySnapshot
    private weak var session: AreaSelectionSession?
    private let hint: String

    private var startPoint: NSPoint?
    private var selection: NSRect = .zero
    private var mouse: NSPoint?
    private var lastDragPoint: NSPoint?
    private var showHint = true

    var hasSelection: Bool { selection.width > 0 || selection.height > 0 }

    init(snapshot: DisplaySnapshot, session: AreaSelectionSession, hint: String) {
        self.snapshot = snapshot
        self.session = session
        self.hint = hint
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    func clearSelection() {
        selection = .zero
        startPoint = nil
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        session?.makeKey(window)
        NSCursor.crosshair.set()
    }

    override func mouseExited(with event: NSEvent) {
        mouse = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = clamp(convert(event.locationInWindow, from: nil))
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        session?.makeKey(window)
        let p = clamp(convert(event.locationInWindow, from: nil))
        startPoint = p
        lastDragPoint = p
        selection = NSRect(origin: p, size: .zero)
        showHint = false
        session?.selectionChanged(in: self)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var start = startPoint else { return }
        let current = clamp(convert(event.locationInWindow, from: nil))
        mouse = current

        if session?.spaceHeld == true, let last = lastDragPoint {
            // Space held: move the whole selection instead of resizing it.
            var dx = current.x - last.x, dy = current.y - last.y
            dx = min(max(dx, -selection.minX), bounds.maxX - selection.maxX)
            dy = min(max(dy, -selection.minY), bounds.maxY - selection.maxY)
            selection = selection.offsetBy(dx: dx, dy: dy)
            start = NSPoint(x: start.x + dx, y: start.y + dy)
            startPoint = start
        } else {
            var w = current.x - start.x, h = current.y - start.y
            if event.modifierFlags.contains(.shift) {   // square
                let side = min(abs(w), abs(h))
                w = w < 0 ? -side : side
                h = h < 0 ? -side : side
            }
            selection = NSRect(x: min(start.x, start.x + w), y: min(start.y, start.y + h), width: abs(w), height: abs(h))
        }
        lastDragPoint = current
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard startPoint != nil else { return }
        startPoint = nil
        let rect = selection.integral.intersection(bounds)
        if rect.width >= 4 && rect.height >= 4 {
            session?.complete(rect: rect, in: self)
        } else {
            selection = .zero
            needsDisplay = true
            _ = session?.clicked(in: self)
        }
    }

    override func rightMouseDown(with event: NSEvent) { session?.cancel() }

    private func clamp(_ p: NSPoint) -> NSPoint {
        NSPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(snapshot.image, in: bounds)

        // Dim everything outside the selection.
        let dim = NSBezierPath(rect: bounds)
        if hasSelection {
            dim.append(NSBezierPath(rect: selection))
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        dim.fill()

        if hasSelection {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            drawSizeLabel()
        } else if let mouse {
            drawCrosshair(at: mouse)
        }

        if let mouse, Settings.showMagnifier {
            drawMagnifier(at: mouse)
        }
        if showHint, NSScreen.withMouse == snapshot.screen {
            drawHint()
        }
    }

    private func drawCrosshair(at p: NSPoint) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: p.y + 0.5)); path.line(to: NSPoint(x: bounds.maxX, y: p.y + 0.5))
        path.move(to: NSPoint(x: p.x + 0.5, y: 0)); path.line(to: NSPoint(x: p.x + 0.5, y: bounds.maxY))
        path.lineWidth = 1
        NSColor.white.withAlphaComponent(0.45).setStroke()
        path.setLineDash([4, 4], count: 2, phase: 0)
        path.stroke()
    }

    private func drawSizeLabel() {
        let text = "\(Int(selection.width)) × \(Int(selection.height))"
        drawPill(text, near: NSPoint(x: selection.maxX, y: selection.minY), below: true)
    }

    private func drawHint() {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let str = NSAttributedString(string: hint, attributes: attrs)
        let size = str.size()
        let rect = NSRect(x: bounds.midX - size.width / 2 - 14, y: bounds.maxY - 90, width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        str.draw(at: NSPoint(x: rect.minX + 14, y: rect.minY + 6))
    }

    private func drawPill(_ text: String, near point: NSPoint, below: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        var rect = NSRect(x: point.x - size.width - 12, y: point.y - size.height - 14, width: size.width + 12, height: size.height + 6)
        if rect.minY < 4 { rect.origin.y = point.y + 6 }
        if rect.minX < 4 { rect.origin.x = 4 }
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
        str.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 3))
    }

    private func drawMagnifier(at p: NSPoint) {
        let pixels = 15                       // pixels sampled per side
        let loupeSize: CGFloat = 120
        let scale = snapshot.scale
        let centerX = Int((p.x * scale).rounded(.down))
        let centerY = Int(((bounds.height - p.y) * scale).rounded(.down))
        let half = pixels / 2
        let sample = CGRect(x: centerX - half, y: centerY - half, width: pixels, height: pixels)
        guard let crop = snapshot.image.cropping(to: sample.intersection(CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height))) else { return }

        var origin = NSPoint(x: p.x + 24, y: p.y - loupeSize - 24)
        if origin.x + loupeSize > bounds.maxX { origin.x = p.x - loupeSize - 24 }
        if origin.y < 0 { origin.y = p.y + 24 }
        let rect = NSRect(origin: origin, size: NSSize(width: loupeSize, height: loupeSize))

        NSGraphicsContext.saveGraphicsState()
        let clip = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        clip.addClip()
        NSColor.black.setFill()
        rect.fill()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.interpolationQuality = .none
            let cell = loupeSize / CGFloat(pixels)
            // Position the (possibly edge-clipped) crop where it belongs within the loupe.
            let offsetX = CGFloat(max(0, -(centerX - half))) * cell
            let offsetTop = CGFloat(max(0, -(centerY - half))) * cell
            let drawRect = NSRect(x: rect.minX + offsetX,
                                  y: rect.maxY - offsetTop - CGFloat(crop.height) * cell,
                                  width: CGFloat(crop.width) * cell, height: CGFloat(crop.height) * cell)
            ctx.draw(crop, in: drawRect)
            // Highlight the center pixel.
            let centerRect = NSRect(x: rect.minX + CGFloat(half) * cell, y: rect.minY + CGFloat(half) * cell, width: cell, height: cell)
            NSColor.systemRed.setStroke()
            NSBezierPath(rect: centerRect).stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let ring = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        ring.lineWidth = 2
        ring.stroke()

        let coords = "\(Int(p.x)), \(Int(bounds.height - p.y))"
        drawPill(coords, near: NSPoint(x: rect.maxX, y: rect.minY), below: true)
    }
}
