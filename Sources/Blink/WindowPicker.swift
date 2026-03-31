import Cocoa
import ScreenCaptureKit

class WindowPicker: NSWindow {
    private var windowList: [SCWindow] = []
    private var completion: ([String: Any]?) -> Void
    private var overlayView: WindowPickerOverlayView!

    init(completion: @escaping ([String: Any]?) -> Void) {
        self.completion = completion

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
        self.backgroundColor = NSColor.clear
        self.level = .screenSaver
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        overlayView = WindowPickerOverlayView(frame: screenFrame)
        self.contentView = overlayView
    }

    func beginSelection() {
        Task {
            await refreshWindowList()
            await MainActor.run {
                self.makeKeyAndOrderFront(nil)
                NSCursor.crosshair.push()
            }
        }
    }

    private func refreshWindowList() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            await MainActor.run {
                // Filter to only include regular windows (exclude system UI and our own window)
                self.windowList = content.windows.filter { window in
                    window.isOnScreen &&
                    window.frame.width > 50 &&
                    window.frame.height > 50 &&
                    window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier
                }
            }
        } catch {
            print("Failed to get window list: \(error)")
        }
    }

    private func windowAtPoint(_ point: NSPoint) -> SCWindow? {
        let screenFrame = NSScreen.screens.reduce(NSRect.zero) { result, screen in
            result.union(screen.frame)
        }

        // Convert to CG coordinates (flipped Y)
        let cgPoint = CGPoint(x: point.x, y: screenFrame.height - point.y)

        for window in windowList {
            if window.frame.contains(cgPoint) {
                return window
            }
        }

        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let point = event.locationInWindow

        if let window = windowAtPoint(point) {
            let screenFrame = NSScreen.screens.reduce(NSRect.zero) { result, screen in
                result.union(screen.frame)
            }

            // Convert CG rect to NS rect (flip Y)
            let frame = window.frame
            let nsRect = NSRect(
                x: frame.origin.x,
                y: screenFrame.height - frame.origin.y - frame.height,
                width: frame.width,
                height: frame.height
            )

            overlayView.highlightRect = nsRect
            overlayView.windowTitle = window.title ?? window.owningApplication?.applicationName ?? "Window"
            overlayView.needsDisplay = true
        } else {
            overlayView.highlightRect = .zero
            overlayView.windowTitle = nil
            overlayView.needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = event.locationInWindow

        NSCursor.pop()
        self.orderOut(nil)

        if let window = windowAtPoint(point) {
            // Convert SCWindow to dictionary format for compatibility
            let windowInfo: [String: Any] = [
                kCGWindowNumber as String: window.windowID,
                kCGWindowBounds as String: [
                    "X": window.frame.origin.x,
                    "Y": window.frame.origin.y,
                    "Width": window.frame.width,
                    "Height": window.frame.height
                ]
            ]
            completion(windowInfo)
        } else {
            completion(nil)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape key
            NSCursor.pop()
            self.orderOut(nil)
            completion(nil)
        }
    }

    override var canBecomeKey: Bool { true }
}

class WindowPickerOverlayView: NSView {
    var highlightRect: NSRect = .zero
    var windowTitle: String?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // Semi-transparent overlay
        NSColor.black.withAlphaComponent(0.2).setFill()
        dirtyRect.fill()

        // Highlight the selected window
        if highlightRect.width > 0 && highlightRect.height > 0 {
            // Clear the highlight area
            NSColor.clear.setFill()
            highlightRect.fill(using: .clear)

            // Draw highlight border
            NSColor.systemBlue.setStroke()
            let path = NSBezierPath(rect: highlightRect)
            path.lineWidth = 4
            path.stroke()

            // Inner glow effect
            NSColor.systemBlue.withAlphaComponent(0.3).setFill()
            NSBezierPath(rect: highlightRect.insetBy(dx: 2, dy: 2)).fill()

            // Draw window title label
            if let title = windowTitle {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                    .foregroundColor: NSColor.white,
                    .backgroundColor: NSColor.black.withAlphaComponent(0.7)
                ]
                let attrString = NSAttributedString(string: " \(title) ", attributes: attrs)
                let labelSize = attrString.size()
                let labelRect = NSRect(
                    x: highlightRect.midX - labelSize.width / 2,
                    y: highlightRect.maxY + 8,
                    width: labelSize.width,
                    height: labelSize.height
                )

                NSColor.black.withAlphaComponent(0.7).setFill()
                NSBezierPath(roundedRect: labelRect.insetBy(dx: -4, dy: -2), xRadius: 4, yRadius: 4).fill()
                attrString.draw(at: NSPoint(x: labelRect.origin.x, y: labelRect.origin.y))
            }
        }
    }
}
