import Cocoa

class SelectionWindow: NSWindow {
    private var startPoint: NSPoint?
    private var selectionRect: NSRect = .zero
    private var selectionView: SelectionView!
    private var completion: ((CGRect?) -> Void)?

    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        // Get the frame that covers all screens
        let screenFrame = NSScreen.screens.reduce(NSRect.zero) { result, screen in
            result.union(screen.frame)
        }

        super.init(
            contentRect: screenFrame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = NSColor.black.withAlphaComponent(0.15)
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        selectionView = SelectionView(frame: screenFrame)
        self.contentView = selectionView
    }

    func beginSelection(completion: @escaping (CGRect?) -> Void) {
        self.completion = completion

        // Update frame in case screen configuration changed
        let screenFrame = NSScreen.screens.reduce(NSRect.zero) { result, screen in
            result.union(screen.frame)
        }
        self.setFrame(screenFrame, display: false)
        selectionView.frame = screenFrame

        // Reset state
        startPoint = nil
        selectionRect = .zero
        selectionView.selectionRect = .zero
        selectionView.needsDisplay = true

        self.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
    }

    override func mouseDown(with event: NSEvent) {
        startPoint = event.locationInWindow
        selectionRect = NSRect(origin: startPoint!, size: .zero)
        selectionView.selectionRect = selectionRect
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = startPoint else { return }
        let current = event.locationInWindow

        let x = min(start.x, current.x)
        let y = min(start.y, current.y)
        let width = abs(current.x - start.x)
        let height = abs(current.y - start.y)

        selectionRect = NSRect(x: x, y: y, width: width, height: height)
        selectionView.selectionRect = selectionRect
        selectionView.needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.pop()
        self.orderOut(nil)

        if selectionRect.width > 5 && selectionRect.height > 5 {
            // Convert from window coordinates to screen coordinates
            let screenFrame = NSScreen.screens.reduce(NSRect.zero) { result, screen in
                result.union(screen.frame)
            }

            // Flip Y coordinate for CGImage coordinate system
            let flippedY = screenFrame.height - selectionRect.origin.y - selectionRect.height

            let cgRect = CGRect(
                x: selectionRect.origin.x,
                y: flippedY,
                width: selectionRect.width,
                height: selectionRect.height
            )

            completion?(cgRect)
        } else {
            completion?(nil)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape key
            NSCursor.pop()
            self.orderOut(nil)
            completion?(nil)
        }
    }

    override var canBecomeKey: Bool { true }
}

class SelectionView: NSView {
    var selectionRect: NSRect = .zero

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Draw the darkened overlay
        NSColor.black.withAlphaComponent(0.15).setFill()
        dirtyRect.fill()

        // Clear the selection area
        if selectionRect.width > 0 && selectionRect.height > 0 {
            NSColor.clear.setFill()
            selectionRect.fill(using: .clear)

            // Draw selection border
            NSColor.white.setStroke()
            let path = NSBezierPath(rect: selectionRect)
            path.lineWidth = 2
            path.stroke()

            // Draw dashed inner border
            NSColor.gray.setStroke()
            let innerPath = NSBezierPath(rect: selectionRect.insetBy(dx: 1, dy: 1))
            innerPath.lineWidth = 1
            innerPath.setLineDash([5, 5], count: 2, phase: 0)
            innerPath.stroke()
        }
    }
}
