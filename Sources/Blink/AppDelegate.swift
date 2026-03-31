import Cocoa
import ServiceManagement

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var screenCapture: ScreenCapture!
    private var hotKeyManager: HotKeyManager!
    private var timeLapseManager: TimeLapseManager!
    private var scrollCaptureManager: ScrollCaptureManager!
    private var launchAtStartupItem: NSMenuItem!
    private var shortcutWindow: ShortcutRecorderWindow?
    private var selectionWindow: SelectionWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        screenCapture = ScreenCapture()
        timeLapseManager = TimeLapseManager(screenCapture: screenCapture)
        scrollCaptureManager = ScrollCaptureManager(screenCapture: screenCapture)
        timeLapseManager.onStateChange = { [weak self] in
            self?.setupMenuBar()
        }
        selectionWindow = SelectionWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        setupMenuBar()
        setupHotKeys()
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Blink")
        }

        let menu = NSMenu()
        let shortcuts = ShortcutManager.shared

        let fullScreenItem = NSMenuItem(title: "Capture Full Screen", action: #selector(captureFullScreen), keyEquivalent: "")
        fullScreenItem.keyEquivalent = ""
        menu.addItem(fullScreenItem)

        let areaItem = NSMenuItem(title: "Capture Area", action: #selector(captureArea), keyEquivalent: "")
        menu.addItem(areaItem)

        let windowItem = NSMenuItem(title: "Capture Window", action: #selector(captureWindow), keyEquivalent: "")
        menu.addItem(windowItem)

        let scrollWindowItem = NSMenuItem(title: "Capture Scrolling Window", action: #selector(captureScrollingWindow), keyEquivalent: "")
        menu.addItem(scrollWindowItem)

        menu.addItem(NSMenuItem.separator())

        // Time-Lapse action item
        switch timeLapseManager.state {
        case .idle:
            menu.addItem(NSMenuItem(title: "Start Time-Lapse", action: #selector(startTimeLapse), keyEquivalent: ""))
        case .recording:
            menu.addItem(NSMenuItem(title: "Stop Time-Lapse (recording...)", action: #selector(stopTimeLapse), keyEquivalent: ""))
        case .processing:
            let processingItem = NSMenuItem(title: "Time-Lapse (processing...)", action: nil, keyEquivalent: "")
            processingItem.isEnabled = false
            menu.addItem(processingItem)
        }

        menu.addItem(NSMenuItem.separator())

        // Shortcuts submenu
        let shortcutsItem = NSMenuItem(title: "Shortcuts", action: nil, keyEquivalent: "")
        let shortcutsMenu = NSMenu()

        let fullScreenShortcutItem = NSMenuItem(
            title: "Full Screen: \(shortcuts.fullScreen.displayString)",
            action: #selector(setFullScreenShortcut),
            keyEquivalent: ""
        )
        shortcutsMenu.addItem(fullScreenShortcutItem)

        let areaShortcutItem = NSMenuItem(
            title: "Area: \(shortcuts.area.displayString)",
            action: #selector(setAreaShortcut),
            keyEquivalent: ""
        )
        shortcutsMenu.addItem(areaShortcutItem)

        let windowShortcutItem = NSMenuItem(
            title: "Window: \(shortcuts.window.displayString)",
            action: #selector(setWindowShortcut),
            keyEquivalent: ""
        )
        shortcutsMenu.addItem(windowShortcutItem)

        let scrollWindowShortcutItem = NSMenuItem(
            title: "Scrolling Window: \(shortcuts.scrollWindow.displayString)",
            action: #selector(setScrollWindowShortcut),
            keyEquivalent: ""
        )
        shortcutsMenu.addItem(scrollWindowShortcutItem)

        shortcutsMenu.addItem(NSMenuItem.separator())

        let resetShortcutsItem = NSMenuItem(
            title: "Reset to Defaults",
            action: #selector(resetShortcuts),
            keyEquivalent: ""
        )
        shortcutsMenu.addItem(resetShortcutsItem)

        shortcutsItem.submenu = shortcutsMenu
        menu.addItem(shortcutsItem)

        // Save Location submenu
        let saveLocationItem = NSMenuItem(title: "Save Location", action: nil, keyEquivalent: "")
        let saveLocationMenu = NSMenu()

        let currentLocationItem = NSMenuItem(title: currentSaveLocationName, action: nil, keyEquivalent: "")
        currentLocationItem.isEnabled = false
        saveLocationMenu.addItem(currentLocationItem)
        saveLocationMenu.addItem(NSMenuItem.separator())
        saveLocationMenu.addItem(NSMenuItem(title: "Choose Folder...", action: #selector(chooseSaveLocation), keyEquivalent: ""))
        saveLocationMenu.addItem(NSMenuItem(title: "Reset to Desktop", action: #selector(resetSaveLocation), keyEquivalent: ""))

        saveLocationItem.submenu = saveLocationMenu
        menu.addItem(saveLocationItem)

        // Time-Lapse Frequency submenu
        let frequencyItem = NSMenuItem(title: "Time-Lapse Frequency", action: nil, keyEquivalent: "")
        let frequencyMenu = NSMenu()
        let currentInterval = timeLapseManager.interval

        let freq1s = NSMenuItem(title: "Every 1 Second", action: #selector(setTimeLapseInterval1s), keyEquivalent: "")
        freq1s.state = currentInterval == 1.0 ? .on : .off
        frequencyMenu.addItem(freq1s)

        let freq5s = NSMenuItem(title: "Every 5 Seconds", action: #selector(setTimeLapseInterval5s), keyEquivalent: "")
        freq5s.state = currentInterval == 5.0 ? .on : .off
        frequencyMenu.addItem(freq5s)

        let freq10s = NSMenuItem(title: "Every 10 Seconds", action: #selector(setTimeLapseInterval10s), keyEquivalent: "")
        freq10s.state = currentInterval == 10.0 ? .on : .off
        frequencyMenu.addItem(freq10s)

        frequencyItem.submenu = frequencyMenu
        menu.addItem(frequencyItem)

        launchAtStartupItem = NSMenuItem(title: "Launch at Startup", action: #selector(toggleLaunchAtStartup), keyEquivalent: "")
        launchAtStartupItem.state = isLaunchAtStartupEnabled ? .on : .off
        menu.addItem(launchAtStartupItem)

        menu.addItem(NSMenuItem.separator())

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    // MARK: - Shortcuts

    @objc private func setFullScreenShortcut() {
        let current = ShortcutManager.shared.fullScreen
        shortcutWindow = ShortcutRecorderWindow(title: "Full Screen", currentShortcut: current) { [weak self] newShortcut in
            if let shortcut = newShortcut {
                ShortcutManager.shared.fullScreen = shortcut
                self?.setupHotKeys()
                self?.setupMenuBar()
            }
            self?.shortcutWindow = nil
        }
        shortcutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func setAreaShortcut() {
        let current = ShortcutManager.shared.area
        shortcutWindow = ShortcutRecorderWindow(title: "Area", currentShortcut: current) { [weak self] newShortcut in
            if let shortcut = newShortcut {
                ShortcutManager.shared.area = shortcut
                self?.setupHotKeys()
                self?.setupMenuBar()
            }
            self?.shortcutWindow = nil
        }
        shortcutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func setWindowShortcut() {
        let current = ShortcutManager.shared.window
        shortcutWindow = ShortcutRecorderWindow(title: "Window", currentShortcut: current) { [weak self] newShortcut in
            if let shortcut = newShortcut {
                ShortcutManager.shared.window = shortcut
                self?.setupHotKeys()
                self?.setupMenuBar()
            }
            self?.shortcutWindow = nil
        }
        shortcutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func setScrollWindowShortcut() {
        let current = ShortcutManager.shared.scrollWindow
        shortcutWindow = ShortcutRecorderWindow(title: "Scrolling Window", currentShortcut: current) { [weak self] newShortcut in
            if let shortcut = newShortcut {
                ShortcutManager.shared.scrollWindow = shortcut
                self?.setupHotKeys()
                self?.setupMenuBar()
            }
            self?.shortcutWindow = nil
        }
        shortcutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func resetShortcuts() {
        ShortcutManager.shared.resetToDefaults()
        setupHotKeys()
        setupMenuBar()
    }

    private func setupHotKeys() {
        hotKeyManager = HotKeyManager()

        let shortcuts = ShortcutManager.shared

        hotKeyManager.register(
            keyCode: shortcuts.fullScreen.keyCode,
            modifiers: HotKeyManager.Modifiers(rawValue: shortcuts.fullScreen.modifiers)
        ) { [weak self] in
            self?.captureFullScreen()
        }

        hotKeyManager.register(
            keyCode: shortcuts.area.keyCode,
            modifiers: HotKeyManager.Modifiers(rawValue: shortcuts.area.modifiers)
        ) { [weak self] in
            self?.captureArea()
        }

        hotKeyManager.register(
            keyCode: shortcuts.window.keyCode,
            modifiers: HotKeyManager.Modifiers(rawValue: shortcuts.window.modifiers)
        ) { [weak self] in
            self?.captureWindow()
        }

        hotKeyManager.register(
            keyCode: shortcuts.scrollWindow.keyCode,
            modifiers: HotKeyManager.Modifiers(rawValue: shortcuts.scrollWindow.modifiers)
        ) { [weak self] in
            self?.captureScrollingWindow()
        }
    }

    // MARK: - Launch at Startup

    private var isLaunchAtStartupEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @objc private func toggleLaunchAtStartup() {
        do {
            if isLaunchAtStartupEnabled {
                try SMAppService.mainApp.unregister()
                launchAtStartupItem.state = .off
            } else {
                try SMAppService.mainApp.register()
                launchAtStartupItem.state = .on
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Failed to update startup setting"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }

    // MARK: - Save Location

    private var currentSaveLocationName: String {
        if let bookmark = UserDefaults.standard.data(forKey: "saveLocationBookmark"),
           let url = resolveBookmark(bookmark) {
            return url.lastPathComponent
        }
        return "Desktop"
    }

    private func resolveBookmark(_ bookmark: Data) -> URL? {
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            return nil
        }
        if isStale {
            if let newBookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(newBookmark, forKey: "saveLocationBookmark")
            }
        }
        return url
    }

    @objc private func chooseSaveLocation() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose where to save screenshots"
        panel.prompt = "Select"

        if panel.runModal() == .OK, let url = panel.url {
            if let bookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: "saveLocationBookmark")
                setupMenuBar()
            }
        }
    }

    @objc private func resetSaveLocation() {
        UserDefaults.standard.removeObject(forKey: "saveLocationBookmark")
        setupMenuBar()
    }

    // MARK: - Time-Lapse

    @objc private func startTimeLapse() {
        timeLapseManager.start()
    }

    @objc private func stopTimeLapse() {
        timeLapseManager.stop()
    }

    @objc private func setTimeLapseInterval1s() {
        timeLapseManager.interval = 1.0
        setupMenuBar()
    }

    @objc private func setTimeLapseInterval5s() {
        timeLapseManager.interval = 5.0
        setupMenuBar()
    }

    @objc private func setTimeLapseInterval10s() {
        timeLapseManager.interval = 10.0
        setupMenuBar()
    }

    // MARK: - Capture Actions

    @objc private func captureFullScreen() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.screenCapture.captureFullScreen()
        }
    }

    @objc private func captureArea() {
        selectionWindow.beginSelection { [weak self] rect in
            guard let rect = rect else { return }
            self?.screenCapture.captureArea(rect)
        }
    }

    @objc private func captureWindow() {
        let windowPicker = WindowPicker { [weak self] windowInfo in
            guard let windowInfo = windowInfo else { return }
            self?.screenCapture.captureWindow(windowInfo)
        }
        windowPicker.beginSelection()
    }

    @objc private func captureScrollingWindow() {
        let windowPicker = WindowPicker { [weak self] windowInfo in
            guard let windowInfo = windowInfo,
                  let windowID = windowInfo[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = windowInfo[kCGWindowBounds as String] as? [String: CGFloat] else {
                return
            }
            let windowFrame = CGRect(
                x: bounds["X"] ?? 0,
                y: bounds["Y"] ?? 0,
                width: bounds["Width"] ?? 0,
                height: bounds["Height"] ?? 0
            )
            self?.scrollCaptureManager.captureScrollingWindow(windowID: windowID, windowFrame: windowFrame)
        }
        windowPicker.beginSelection()
    }

    @objc private func quitApp() {
        if timeLapseManager.state == .recording {
            let alert = NSAlert()
            alert.messageText = "Time-Lapse in Progress"
            alert.informativeText = "A time-lapse is currently recording. Quitting will discard the captured frames."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Quit Anyway")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
            timeLapseManager.cancel()
        }
        NSApplication.shared.terminate(nil)
    }
}
