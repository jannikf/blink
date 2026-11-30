import Carbon
import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var recordingTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Logger.shared.log("applicationDidFinishLaunching — screen recording permission: \(Permissions.hasScreenRecording)")

        CaptureEngine.shared.excludedWindowNumbers = { ChromeWindows.windowNumbers }

        HotKeyManager.shared.handler = { action in CaptureCoordinator.shared.perform(action) }
        HotKeyManager.shared.registerAll()
        NotificationCenter.default.addObserver(forName: ShortcutStore.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HotKeyManager.shared.registerAll() }
        }
        // Key names depend on the keyboard layout.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NotificationCenter.default.post(name: ShortcutStore.didChange, object: nil) }
        }

        ScreenRecorder.shared.onStateChange = { [weak self] in self?.updateStatusItem() }
        TimeLapseManager.shared.onStateChange = { [weak self] in self?.updateStatusItem() }

        setupStatusItem()
        setupMainMenu()
        HistoryStore.shared.refreshMissingFiles()

        CaptureEngine.shared.prewarm()
        TextRecognizer.prewarm()
        Updater.shared.start()
        if !Permissions.hasScreenRecording {
            // Shows the system prompt once and makes Blink appear in the Screen Recording list.
            Permissions.requestScreenRecording()
        }
        if Settings.showWindowOnLaunch {
            CaptureBarController.shared.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        CaptureBarController.shared.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let recording = ScreenRecorder.shared.state == .recording
        let timeLapse = TimeLapseManager.shared.state == .recording
        guard recording || timeLapse else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = recording ? "A screen recording is in progress" : "A time-lapse is in progress"
        alert.informativeText = recording ? "The recording will be stopped and saved before Blink quits." : "Quitting now discards it."
        alert.addButton(withTitle: recording ? "Stop & Quit" : "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        TimeLapseManager.shared.cancel()
        if recording {
            ScreenRecorder.shared.stopAndWait { NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
        return .terminateNow
    }

    // MARK: - Status item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusMenu.delegate = self
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        recordingTimer?.invalidate()
        recordingTimer = nil

        switch (ScreenRecorder.shared.state, TimeLapseManager.shared.state) {
        case (.recording, _):
            // One click stops the recording.
            button.image = tinted("stop.circle.fill", .systemRed)
            statusItem.menu = nil
            button.target = self
            button.action = #selector(stopRecording)
            updateRecordingTitle()
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateRecordingTitle() }
            }
            RunLoop.main.add(t, forMode: .common)
            recordingTimer = t
        case (_, .recording):
            button.image = tinted("timelapse", .systemRed)
            button.title = ""
            useBarClick(button)
        case (.starting, _), (.finishing, _), (_, .processing):
            button.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Working")
            button.title = ""
            useBarClick(button)
        default:
            button.image = BlinkLogo.template()
            button.title = ""
            useBarClick(button)
        }
    }

    /// Left click opens the capture bar; right-click (or ⌃-click) shows the full menu.
    private func useBarClick(_ button: NSStatusBarButton) {
        statusItem.menu = nil
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            CaptureBarController.shared.hide()
            statusItem.menu = statusMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            CaptureBarController.shared.toggle()
        }
    }

    private func updateRecordingTitle() {
        guard let start = ScreenRecorder.shared.startDate else { return }
        let s = Int(Date().timeIntervalSince(start))
        statusItem.button?.title = String(format: " %d:%02d", s / 60, s % 60)
        statusItem.button?.imagePosition = .imageLeading
    }

    private func tinted(_ symbol: String, _ color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(paletteColors: [color])
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        image?.isTemplate = false
        return image
    }

    @objc private func stopRecording() { ScreenRecorder.shared.stop() }

    /// Rebuilt each time the menu opens, so it always reflects current state.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        menu.removeAllItems()

        for action in CaptureAction.allCases {
            let item = menu.addItem(withTitle: action.title, action: #selector(menuCapture(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            item.image = NSImage(systemSymbolName: action.symbolName, accessibilityDescription: nil)
            if let shortcut = ShortcutStore.shared.shortcut(for: action), !shortcut.keyEquivalent.isEmpty {
                item.keyEquivalent = shortcut.keyEquivalent
                item.keyEquivalentModifierMask = shortcut.cocoaModifiers
            }
        }

        let timer = NSMenuItem(title: "Capture Area with Timer", action: nil, keyEquivalent: "")
        timer.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let timerMenu = NSMenu()
        for seconds in [3, 5, 10] {
            let item = timerMenu.addItem(withTitle: "\(seconds) Seconds", action: #selector(menuTimedCapture(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
        }
        timerMenu.addItem(.separator())
        for seconds in [5, 10] {
            let item = timerMenu.addItem(withTitle: "Full Screen in \(seconds) Seconds", action: #selector(menuTimedFullScreen(_:)), keyEquivalent: "")
            item.target = self
            item.tag = seconds
        }
        timer.submenu = timerMenu
        menu.addItem(timer)

        menu.addItem(.separator())
        let tl = TimeLapseManager.shared
        let tlItem: NSMenuItem
        switch tl.state {
        case .idle: tlItem = NSMenuItem(title: "Start Time-Lapse", action: #selector(toggleTimeLapse), keyEquivalent: "")
        case .recording: tlItem = NSMenuItem(title: "Stop Time-Lapse (\(tl.frameCount) frames)", action: #selector(toggleTimeLapse), keyEquivalent: "")
        case .processing: tlItem = NSMenuItem(title: "Saving Time-Lapse…", action: nil, keyEquivalent: "")
        }
        tlItem.target = self
        tlItem.image = NSImage(systemSymbolName: "timelapse", accessibilityDescription: nil)
        menu.addItem(tlItem)

        let recent = HistoryStore.shared.items.prefix(6)
        if !recent.isEmpty {
            menu.addItem(.separator())
            let recentItem = NSMenuItem(title: "Recent Captures", action: nil, keyEquivalent: "")
            recentItem.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
            let sub = NSMenu()
            for capture in recent {
                let item = sub.addItem(withTitle: capture.fileURL.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = capture.id.uuidString
                if capture.kind == .video {
                    item.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)
                } else if let thumb = HistoryStore.shared.thumbnail(for: capture, maxPixel: 120) {
                    let size = NSSize(width: 40, height: 40 * thumb.size.height / max(thumb.size.width, 1))
                    let small = NSImage(size: size, flipped: false) { rect in thumb.draw(in: rect); return true }
                    item.image = small
                }
            }
            recentItem.submenu = sub
            menu.addItem(recentItem)
        }
        if PinManager.shared.count > 0 {
            let item = menu.addItem(withTitle: "Close All Pinned Images", action: #selector(closePins), keyEquivalent: "")
            item.target = self
        }

        menu.addItem(.separator())
        add(to: menu, "Show Capture Bar", "menubar.dock.rectangle", #selector(openMainWindow), key: "o")
        add(to: menu, "Open Screenshots Folder", "folder", #selector(openFolder))
        add(to: menu, "Settings…", "gearshape", #selector(openSettings), key: ",")
        add(to: menu, "Check for Updates…", "arrow.triangle.2.circlepath", #selector(checkForUpdates))
        menu.addItem(.separator())
        add(to: menu, "Quit Blink", "power", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(to menu: NSMenu, _ title: String, _ symbol: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    // MARK: - Actions

    @objc private func menuCapture(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = CaptureAction(rawValue: raw) else { return }
        // Let the menu close before overlays appear / pixels are grabbed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { CaptureCoordinator.shared.perform(action) }
    }

    @objc private func menuTimedCapture(_ sender: NSMenuItem) {
        CaptureCoordinator.shared.perform(.area, delay: sender.tag)
    }

    @objc private func menuTimedFullScreen(_ sender: NSMenuItem) {
        CaptureCoordinator.shared.perform(.fullScreen, delay: sender.tag)
    }

    @objc private func toggleTimeLapse() {
        switch TimeLapseManager.shared.state {
        case .idle: TimeLapseManager.shared.start()
        case .recording: TimeLapseManager.shared.stop()
        case .processing: break
        }
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let item = HistoryStore.shared.items.first(where: { $0.id.uuidString == id }) else { return }
        if item.kind == .image { EditorWindowController.open(item: item) } else { NSWorkspace.shared.open(item.fileURL) }
    }

    @objc private func closePins() { PinManager.shared.closeAll() }
    @objc func openMainWindow() { CaptureBarController.shared.show() }
    @objc private func openFolder() { NSWorkspace.shared.open(Settings.saveDirectory) }
    @objc func openSettings() { CaptureBarController.shared.showSettings() }
    @objc private func checkForUpdates() { Updater.shared.check(userInitiated: true) }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: - Main menu (visible while a Blink window is open; also enables ⌘C/⌘V/⌘Z in text fields)

    private func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Blink", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Blink", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Blink", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Open Blink Window", action: #selector(openMainWindow), keyEquivalent: "0").target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}
