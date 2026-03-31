import Cocoa
import Carbon

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32

    var displayString: String {
        var parts: [String] = []

        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }

        parts.append(keyCodeToString(keyCode))

        return parts.joined()
    }

    private func keyCodeToString(_ keyCode: UInt32) -> String {
        let keyMap: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X",
            8: "C", 9: "V", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R",
            16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6",
            23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0",
            30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L",
            38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/",
            45: "N", 46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`",
            51: "Delete", 53: "Esc", 96: "F5", 97: "F6", 98: "F7", 99: "F3",
            100: "F8", 101: "F9", 103: "F11", 105: "F13", 107: "F14",
            109: "F10", 111: "F12", 113: "F15", 118: "F4", 119: "F2",
            120: "F1", 121: "F10", 122: "F1", 123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return keyMap[keyCode] ?? "?"
    }

    static let defaultFullScreen = Shortcut(keyCode: 18, modifiers: UInt32(cmdKey | shiftKey))
    static let defaultArea = Shortcut(keyCode: 19, modifiers: UInt32(cmdKey | shiftKey))
    static let defaultWindow = Shortcut(keyCode: 20, modifiers: UInt32(cmdKey | shiftKey))
    static let defaultScrollWindow = Shortcut(keyCode: 21, modifiers: UInt32(cmdKey | shiftKey))
}

class ShortcutManager {
    static let shared = ShortcutManager()

    private let fullScreenKey = "shortcut_fullScreen"
    private let areaKey = "shortcut_area"
    private let windowKey = "shortcut_window"
    private let scrollWindowKey = "shortcut_scrollWindow"

    var fullScreen: Shortcut {
        get { loadShortcut(key: fullScreenKey) ?? .defaultFullScreen }
        set { saveShortcut(newValue, key: fullScreenKey) }
    }

    var area: Shortcut {
        get { loadShortcut(key: areaKey) ?? .defaultArea }
        set { saveShortcut(newValue, key: areaKey) }
    }

    var window: Shortcut {
        get { loadShortcut(key: windowKey) ?? .defaultWindow }
        set { saveShortcut(newValue, key: windowKey) }
    }

    var scrollWindow: Shortcut {
        get { loadShortcut(key: scrollWindowKey) ?? .defaultScrollWindow }
        set { saveShortcut(newValue, key: scrollWindowKey) }
    }

    private func loadShortcut(key: String) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) else {
            return nil
        }
        return shortcut
    }

    private func saveShortcut(_ shortcut: Shortcut, key: String) {
        if let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func resetToDefaults() {
        UserDefaults.standard.removeObject(forKey: fullScreenKey)
        UserDefaults.standard.removeObject(forKey: areaKey)
        UserDefaults.standard.removeObject(forKey: windowKey)
        UserDefaults.standard.removeObject(forKey: scrollWindowKey)
    }
}

class ShortcutRecorderWindow: NSWindow {
    private var recordingField: ShortcutRecorderField!
    private var completion: ((Shortcut?) -> Void)?
    private var captureType: String = ""

    init(title: String, currentShortcut: Shortcut, completion: @escaping (Shortcut?) -> Void) {
        self.completion = completion
        self.captureType = title

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 140),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )

        self.title = "Set Shortcut"
        self.isReleasedWhenClosed = false
        self.center()

        setupUI(title: title, currentShortcut: currentShortcut)
    }

    private func setupUI(title: String, currentShortcut: Shortcut) {
        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))

        let label = NSTextField(labelWithString: "Shortcut for \(title):")
        label.frame = NSRect(x: 20, y: 100, width: 280, height: 20)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        contentView.addSubview(label)

        recordingField = ShortcutRecorderField(frame: NSRect(x: 20, y: 60, width: 280, height: 30))
        recordingField.shortcut = currentShortcut
        contentView.addSubview(recordingField)

        let hint = NSTextField(labelWithString: "Click and press new shortcut")
        hint.frame = NSRect(x: 20, y: 35, width: 280, height: 16)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        contentView.addSubview(hint)

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancelButton.frame = NSRect(x: 120, y: 10, width: 80, height: 24)
        cancelButton.bezelStyle = .rounded
        contentView.addSubview(cancelButton)

        let saveButton = NSButton(title: "Save", target: self, action: #selector(savePressed))
        saveButton.frame = NSRect(x: 210, y: 10, width: 80, height: 24)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        contentView.addSubview(saveButton)

        self.contentView = contentView
    }

    @objc private func cancelPressed() {
        completion?(nil)
        close()
    }

    @objc private func savePressed() {
        completion?(recordingField.shortcut)
        close()
    }
}

class ShortcutRecorderField: NSView {
    var shortcut: Shortcut = .defaultFullScreen {
        didSet { needsDisplay = true }
    }

    private var isRecording = false

    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        layer?.backgroundColor = (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.1) : NSColor.controlBackgroundColor).cgColor
        layer?.borderColor = (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor

        let text = isRecording ? "Press shortcut..." : shortcut.displayString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: isRecording ? NSColor.controlAccentColor : NSColor.labelColor
        ]

        let attrString = NSAttributedString(string: text, attributes: attrs)
        let textSize = attrString.size()
        let textRect = NSRect(
            x: (bounds.width - textSize.width) / 2,
            y: (bounds.height - textSize.height) / 2,
            width: textSize.width,
            height: textSize.height
        )
        attrString.draw(in: textRect)
    }

    override func mouseDown(with event: NSEvent) {
        isRecording = true
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Require at least Command or Control modifier
        guard modifiers.contains(.command) || modifiers.contains(.control) else {
            return
        }

        var carbonModifiers: UInt32 = 0
        if modifiers.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }
        if modifiers.contains(.option) { carbonModifiers |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbonModifiers |= UInt32(controlKey) }

        shortcut = Shortcut(keyCode: UInt32(event.keyCode), modifiers: carbonModifiers)
        isRecording = false
        needsDisplay = true
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        needsDisplay = true
        return super.resignFirstResponder()
    }
}
