import Cocoa
import SwiftUI

/// Click to record a new shortcut. Esc cancels, ⌫ clears the shortcut.
final class ShortcutRecorderField: NSView {
    var shortcut: Shortcut? { didSet { needsDisplay = true } }
    var onChange: ((Shortcut?) -> Void)?
    var hasConflict = false { didSet { needsDisplay = true } }

    private var isRecording = false {
        didSet {
            needsDisplay = true
            MainActor.assumeIsolated { HotKeyManager.shared.isSuspended = isRecording }
        }
    }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor).setFill()
        path.fill()
        (isRecording ? NSColor.controlAccentColor : (hasConflict ? NSColor.systemOrange : NSColor.separatorColor)).setStroke()
        path.lineWidth = 1
        path.stroke()

        let text: String
        let color: NSColor
        if isRecording {
            text = "Type shortcut…"
            color = .controlAccentColor
        } else if let shortcut {
            text = shortcut.displayString
            color = .labelColor
        } else {
            text = "Click to record"
            color = .tertiaryLabelColor
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: color,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        str.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }

    override func mouseDown(with event: NSEvent) {
        isRecording.toggle()
        if isRecording { window?.makeFirstResponder(self) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Catch ⌘-combinations before the menu does.
        guard isRecording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

        if flags.isEmpty && Int(event.keyCode) == 53 { // Esc
            isRecording = false
            return
        }
        if flags.isEmpty && (Int(event.keyCode) == 51 || Int(event.keyCode) == 117) { // ⌫ / ⌦
            isRecording = false
            shortcut = nil
            onChange?(nil)
            return
        }
        // Require ⌘ or ⌃ (or ⌥ with another modifier) so plain typing is never hijacked; F-keys are fine alone.
        let isFunctionKey = (96...122).contains(Int(event.keyCode))
        let strongModifier = flags.contains(.command) || flags.contains(.control)
            || (flags.contains(.option) && flags.contains(.shift))
        guard strongModifier || isFunctionKey else { NSSound.beep(); return }

        let newShortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: Shortcut.carbonModifiers(from: flags))
        isRecording = false
        shortcut = newShortcut
        onChange?(newShortcut)
    }

    override func resignFirstResponder() -> Bool {
        if isRecording { isRecording = false }
        return super.resignFirstResponder()
    }

    private var resignObserver: NSObjectProtocol?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isRecording { isRecording = false }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let newWindow {
            // Stop recording as soon as the window loses focus — otherwise hotkeys stay suspended.
            resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: newWindow, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if self?.isRecording == true { self?.isRecording = false }
                }
            }
        }
        super.viewWillMove(toWindow: newWindow)
    }
}

struct ShortcutRecorderView: NSViewRepresentable {
    let action: CaptureAction
    var shortcut: Shortcut?
    var hasConflict: Bool
    var onChange: (Shortcut?) -> Void

    func makeNSView(context: Context) -> ShortcutRecorderField {
        let field = ShortcutRecorderField()
        field.shortcut = shortcut
        field.hasConflict = hasConflict
        field.onChange = onChange
        return field
    }

    func updateNSView(_ field: ShortcutRecorderField, context: Context) {
        field.shortcut = shortcut
        field.hasConflict = hasConflict
        field.onChange = onChange
    }
}
