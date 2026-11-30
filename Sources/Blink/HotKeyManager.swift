import Cocoa
import Carbon

/// Everything Blink can bind a global keyboard shortcut to.
enum CaptureAction: String, CaseIterable, Identifiable {
    case fullScreen, area, window, scrolling, text, recording

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullScreen: return "Capture Full Screen"
        case .area: return "Capture Area"
        case .window: return "Capture Window"
        case .scrolling: return "Capture Scrolling Area"
        case .text: return "Capture Text (OCR)"
        case .recording: return "Record Screen"
        }
    }

    var shortTitle: String {
        switch self {
        case .fullScreen: return "Full Screen"
        case .area: return "Area"
        case .window: return "Window"
        case .scrolling: return "Scrolling"
        case .text: return "Text"
        case .recording: return "Record"
        }
    }

    var symbolName: String {
        switch self {
        case .fullScreen: return "display"
        case .area: return "crop"
        case .window: return "macwindow"
        case .scrolling: return "scroll"
        case .text: return "text.viewfinder"
        case .recording: return "record.circle"
        }
    }

    /// Kept identical to the old keys so existing custom shortcuts survive the upgrade.
    var defaultsKey: String {
        switch self {
        case .fullScreen: return "shortcut_fullScreen"
        case .area: return "shortcut_area"
        case .window: return "shortcut_window"
        case .scrolling: return "shortcut_scrolling"
        case .text: return "shortcut_text"
        case .recording: return "shortcut_recording"
        }
    }

    var defaultShortcut: Shortcut? {
        let cmdShift = UInt32(cmdKey | shiftKey)
        switch self {
        case .fullScreen: return Shortcut(keyCode: UInt32(kVK_ANSI_1), modifiers: cmdShift)
        case .area: return Shortcut(keyCode: UInt32(kVK_ANSI_2), modifiers: cmdShift)
        // ⇧⌘3 belongs to macOS's own screenshot tool, so Window uses ⌥⇧⌘3.
        case .window: return Shortcut(keyCode: UInt32(kVK_ANSI_3), modifiers: cmdShift | UInt32(optionKey))
        case .scrolling: return Shortcut(keyCode: UInt32(kVK_ANSI_9), modifiers: cmdShift)
        case .text: return Shortcut(keyCode: UInt32(kVK_ANSI_7), modifiers: cmdShift)
        case .recording: return Shortcut(keyCode: UInt32(kVK_ANSI_8), modifiers: cmdShift)
        }
    }
}

struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt32
    var modifiers: UInt32  // Carbon modifier flags

    var displayString: String { modifierSymbols + keyName }

    var modifierSymbols: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        return m
    }

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_DownArrow: "↓", kVK_UpArrow: "↑",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// Key name according to the *current* keyboard layout (e.g. Danish "Æ"), not a hard-coded US map.
    var keyName: String {
        if let special = Shortcut.specialKeys[Int(keyCode)] { return special }
        return Shortcut.translate(keyCode: keyCode)?.uppercased() ?? "#\(keyCode)"
    }

    /// Lower-case character for NSMenuItem.keyEquivalent (display only).
    var keyEquivalent: String {
        if Shortcut.specialKeys[Int(keyCode)] != nil { return "" }
        return Shortcut.translate(keyCode: keyCode)?.lowercased() ?? ""
    }

    private static func translate(keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
                ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutPtr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return nil
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(layoutPtr).takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes { raw -> String? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeyState: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeyState, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let s = String(utf16CodeUnits: chars, count: length)
            return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
        }
    }
}

/// macOS's own screenshot shortcuts (⇧⌘3, ⇧⌘4, ⇧⌘5, …). If Blink registers the same combination,
/// both fire: macOS takes its screenshot *and* Blink starts its capture.
enum SystemScreenshotShortcuts {
    /// Symbolic hot key IDs in com.apple.symbolichotkeys, with their factory key and modifiers.
    private static let factory: [(id: Int, name: String, keyCode: Int, modifiers: UInt32)] = [
        (28, "Save picture of screen", kVK_ANSI_3, UInt32(cmdKey | shiftKey)),
        (29, "Copy picture of screen", kVK_ANSI_3, UInt32(cmdKey | shiftKey | controlKey)),
        (30, "Save picture of selected area", kVK_ANSI_4, UInt32(cmdKey | shiftKey)),
        (31, "Copy picture of selected area", kVK_ANSI_4, UInt32(cmdKey | shiftKey | controlKey)),
        (184, "Screenshot and recording options", kVK_ANSI_5, UInt32(cmdKey | shiftKey)),
        (181, "Save picture of the Touch Bar", kVK_ANSI_6, UInt32(cmdKey | shiftKey)),
    ]
    /// The ones "Turn off" disables (the Touch Bar one is harmless to leave).
    private static let managedIDs = [28, 29, 30, 31, 184]

    /// Currently enabled macOS screenshot shortcuts, by combination.
    static func enabled() -> [Shortcut: String] {
        let all = (UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")) ?? [:]
        var result: [Shortcut: String] = [:]
        for entry in factory {
            var keyCode = entry.keyCode
            var modifiers = entry.modifiers
            if let stored = all[String(entry.id)] as? [String: Any] {
                if (stored["enabled"] as? Bool) == false || (stored["enabled"] as? Int) == 0 { continue }
                if let value = stored["value"] as? [String: Any], let params = value["parameters"] as? [Int], params.count == 3 {
                    keyCode = params[1]
                    modifiers = Shortcut.carbonModifiers(from: NSEvent.ModifierFlags(rawValue: UInt(params[2])))
                }
            }
            result[Shortcut(keyCode: UInt32(keyCode), modifiers: modifiers)] = entry.name
        }
        return result
    }

    static var anyEnabled: Bool {
        let names = Set(factory.filter { managedIDs.contains($0.id) }.map(\.name))
        return enabled().values.contains { names.contains($0) }
    }

    /// Turns macOS's screenshot shortcuts off (as in System Settings → Keyboard → Keyboard
    /// Shortcuts → Screenshots) and applies the change without logging out.
    static func disableAll() {
        for entry in factory where managedIDs.contains(entry.id) {
            let ascii = 65535
            let mods = Int(Shortcut(keyCode: UInt32(entry.keyCode), modifiers: entry.modifiers).cocoaModifiers.rawValue)
            let plist = "<dict><key>enabled</key><false/><key>value</key><dict><key>parameters</key><array><integer>\(ascii)</integer><integer>\(entry.keyCode)</integer><integer>\(mods)</integer></array><key>type</key><string>standard</string></dict></dict>"
            run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add", String(entry.id), plist])
        }
        run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
        Logger.shared.log("Turned off macOS screenshot shortcuts")
    }

    static func openKeyboardShortcutsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Logger.shared.error("\(path) failed: \(error)")
        }
    }
}

/// Persists shortcuts. An explicitly cleared shortcut is stored as empty data.
final class ShortcutStore {
    static let shared = ShortcutStore()
    static let didChange = Notification.Name("BlinkShortcutsDidChange")

    func shortcut(for action: CaptureAction) -> Shortcut? {
        guard let data = UserDefaults.standard.data(forKey: action.defaultsKey) else {
            return action.defaultShortcut
        }
        if data.isEmpty { return nil }
        return (try? JSONDecoder().decode(Shortcut.self, from: data)) ?? action.defaultShortcut
    }

    func set(_ shortcut: Shortcut?, for action: CaptureAction) {
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            // A key combination can only drive one action: clear it elsewhere.
            for other in CaptureAction.allCases where other != action && self.shortcut(for: other) == shortcut {
                UserDefaults.standard.set(Data(), forKey: other.defaultsKey)
            }
            UserDefaults.standard.set(data, forKey: action.defaultsKey)
        } else {
            UserDefaults.standard.set(Data(), forKey: action.defaultsKey)
        }
        NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil)
    }

    func resetToDefaults() {
        CaptureAction.allCases.forEach { UserDefaults.standard.removeObject(forKey: $0.defaultsKey) }
        NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil)
    }
}

/// Registers global hotkeys through Carbon. A single long-lived instance owns one event handler;
/// re-registering only swaps the hot keys, so there is never a window where two managers fight.
@MainActor
final class HotKeyManager: ObservableObject {
    static let shared = HotKeyManager()

    /// Actions whose shortcut could not be registered (usually taken by macOS or another app).
    @Published private(set) var failedActions: Set<CaptureAction> = []
    /// Actions whose shortcut is also a macOS screenshot shortcut, with that shortcut's name.
    /// These are not registered, so one key press never triggers both.
    @Published private(set) var systemConflicts: [CaptureAction: String] = [:]

    var handler: ((CaptureAction) -> Void)?

    /// While true (e.g. while recording a new shortcut) all hotkeys are unregistered, so the
    /// recorder can receive combinations that are currently bound.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended { unregisterAll() } else { registerAll() }
        }
    }

    private var refs: [EventHotKeyRef] = []
    private var actionsByID: [UInt32: CaptureAction] = [:]
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x424C4E4B // 'BLNK'

    private init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard err == noErr else { return err }
            let id = hotKeyID.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated { HotKeyManager.shared.fire(id: id) }
            }
            return noErr
        }, 1, &eventType, nil, &eventHandler)
        if status != noErr {
            Logger.shared.error("InstallEventHandler failed: \(status)")
        }
    }

    private func unregisterAll() {
        for ref in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        actionsByID.removeAll()
    }

    func registerAll() {
        unregisterAll()
        guard !isSuspended else { return }
        var failed: Set<CaptureAction> = []
        var conflicts: [CaptureAction: String] = [:]
        let system = SystemScreenshotShortcuts.enabled()

        for (index, action) in CaptureAction.allCases.enumerated() {
            guard let shortcut = ShortcutStore.shared.shortcut(for: action) else { continue }
            if let name = system[shortcut] {
                conflicts[action] = name
                failed.insert(action)
                Logger.shared.error("Not registering \(shortcut.displayString) for \(action.rawValue): macOS uses it for \"\(name)\"")
                continue
            }
            let id = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                             EventHotKeyID(signature: signature, id: id),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actionsByID[id] = action
            } else {
                failed.insert(action)
                Logger.shared.error("Could not register \(shortcut.displayString) for \(action.rawValue) (status \(status)) — probably used by another app")
            }
        }
        failedActions = failed
        systemConflicts = conflicts
        Logger.shared.log("Registered \(refs.count) hotkeys")
    }

    private func fire(id: UInt32) {
        guard !isSuspended, let action = actionsByID[id] else { return }
        Logger.shared.log("Hotkey fired: \(action.rawValue)")
        handler?(action)
    }
}
