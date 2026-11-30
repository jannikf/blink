import Cocoa

/// Hover to highlight a window, click to capture it. One overlay per display; the session
/// owns its panels for its whole lifetime (the old picker was a local variable that could be
/// deallocated while still on screen).
@MainActor
final class WindowPickerSession {
    private var completion: ((OnScreenWindow?) -> Void)?
    private var panels: [OverlayPanel] = []
    private var views: [WindowPickerView] = []
    private let windows: [OnScreenWindow]
    private(set) var hovered: OnScreenWindow?

    init(completion: @escaping (OnScreenWindow?) -> Void) {
        self.completion = completion
        self.windows = WindowList.visibleWindows()
    }

    func begin() {
        let mouseScreen = NSScreen.withMouse
        for screen in NSScreen.screens {
            let panel = OverlayPanel(screen: screen)
            let view = WindowPickerView(screenFrame: screen.frame, session: self)
            view.frame = NSRect(origin: .zero, size: screen.frame.size)
            panel.contentView = view
            panel.onKeyDown = { [weak self] event in
                guard event.keyCode == 53 else { return false }
                self?.finish(nil)
                return true
            }
            panels.append(panel)
            views.append(view)
            panel.orderFrontRegardless()
            if screen == mouseScreen { panel.makeKey() }
        }
        if !panels.contains(where: \.isKeyWindow) { panels.first?.makeKey() }
        updateHover(globalPoint: NSEvent.mouseLocation)
    }

    func updateHover(globalPoint: NSPoint) {
        let newHover = windows.first { $0.frame.contains(globalPoint) }
        if newHover?.id != hovered?.id {
            hovered = newHover
            views.forEach { $0.needsDisplay = true }
        }
    }

    func click(globalPoint: NSPoint) {
        updateHover(globalPoint: globalPoint)
        if let hovered { finish(hovered) }
    }

    func cancel() { finish(nil) }

    func makeKey(_ window: NSWindow?) {
        guard let window, !window.isKeyWindow else { return }
        window.makeKey()
    }

    private func finish(_ result: OnScreenWindow?) {
        guard let completion else { return }
        self.completion = nil
        panels.forEach { $0.onKeyDown = nil; $0.orderOut(nil) }
        NSCursor.arrow.set()
        DispatchQueue.main.async {
            completion(result)
            self.panels.removeAll()
            self.views.removeAll()
        }
    }
}

final class WindowPickerView: NSView {
    private let screenFrame: NSRect
    private weak var session: WindowPickerSession?

    init(screenFrame: NSRect, session: WindowPickerSession) {
        self.screenFrame = screenFrame
        self.session = session
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) { session?.makeKey(window) }

    private func globalPoint(_ event: NSEvent) -> NSPoint {
        let local = convert(event.locationInWindow, from: nil)
        return NSPoint(x: local.x + screenFrame.minX, y: local.y + screenFrame.minY)
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.pointingHand.set()
        session?.updateHover(globalPoint: globalPoint(event))
    }

    override func mouseDown(with event: NSEvent) {
        session?.click(globalPoint: globalPoint(event))
    }

    override func rightMouseDown(with event: NSEvent) { session?.cancel() }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.12).setFill()
        bounds.fill()

        guard let hovered = session?.hovered else { return }
        let local = hovered.frame.offsetBy(dx: -screenFrame.minX, dy: -screenFrame.minY)
        guard local.intersects(bounds) else { return }

        NSColor.clear.setFill()
        local.fill(using: .copy)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        local.fill()
        NSColor.controlAccentColor.setStroke()
        let border = NSBezierPath(rect: local.insetBy(dx: 1.5, dy: 1.5))
        border.lineWidth = 3
        border.stroke()

        let name = hovered.title.isEmpty ? hovered.ownerName : "\(hovered.ownerName) — \(hovered.title)"
        let size = "\(Int(hovered.frame.width)) × \(Int(hovered.frame.height))"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white]
        let subAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.white.withAlphaComponent(0.8)]
        let title = NSAttributedString(string: String(name.prefix(80)), attributes: attrs)
        let sub = NSAttributedString(string: size, attributes: subAttrs)
        let w = max(title.size().width, sub.size().width) + 24
        let h = title.size().height + sub.size().height + 14
        let visible = local.intersection(bounds)
        let box = NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        title.draw(at: NSPoint(x: box.midX - title.size().width / 2, y: box.minY + 6 + sub.size().height + 2))
        sub.draw(at: NSPoint(x: box.midX - sub.size().width / 2, y: box.minY + 6))
    }
}
