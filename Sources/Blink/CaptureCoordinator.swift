import Cocoa

/// Single entry point for every capture. Owns the active overlay session (so it can never be
/// deallocated mid-use) and refuses to start a second capture while one is in progress.
@MainActor
final class CaptureCoordinator: ObservableObject {
    static let shared = CaptureCoordinator()

    @Published private(set) var isBusy = false

    private var areaSession: AreaSelectionSession?
    private var windowSession: WindowPickerSession?
    private var countdown: CountdownHUD?

    func perform(_ action: CaptureAction, delay: Int = 0) {
        if action == .recording, ScreenRecorder.shared.state == .recording {
            ScreenRecorder.shared.stop()   // the record shortcut toggles
            return
        }
        if ScrollCaptureController.shared.isActive {
            // The scrolling shortcut finishes a running scrolling capture; other captures wait.
            if action == .scrolling { ScrollCaptureController.shared.finish(save: true) } else { NSSound.beep() }
            return
        }
        guard NSApp.modalWindow == nil else {
            // A modal alert/panel would swallow all input to the overlay.
            Logger.shared.log("Ignoring \(action.rawValue): a modal dialog is open")
            NSSound.beep()
            return
        }
        guard !isBusy else {
            Logger.shared.log("Ignoring \(action.rawValue): a capture is already in progress")
            return
        }
        guard !ScreenRecorder.shared.isActive || action != .recording else { return }
        guard Permissions.hasScreenRecording else {
            Logger.shared.error("Screen Recording permission missing")
            Notifier.showPermissionHelp()
            return
        }
        isBusy = true
        PreviewManager.shared.dismissUnpinned()

        let run = { [weak self] in
            guard let self else { return }
            switch action {
            case .fullScreen: self.captureFullScreen()
            case .area: self.captureArea(forText: false)
            case .text: self.captureArea(forText: true)
            case .window: self.captureWindow()
            case .recording: self.selectRecordingArea()
            case .scrolling: self.selectScrollingArea()
            }
        }

        if delay > 0 {
            let hud = CountdownHUD(seconds: delay) { [weak self] cancelled in
                self?.countdown = nil
                if cancelled { self?.finish() } else { run() }
            }
            countdown = hud
            hud.start()
        } else {
            // No need to wait for our hidden windows to leave the screen: every capture filter
            // excludes all of Blink's own windows anyway.
            run()
        }
    }

    // MARK: Modes

    private func captureFullScreen() {
        guard let screen = NSScreen.withMouse else { finish(); return }
        Task {
            do {
                let image = try await CaptureEngine.shared.captureScreen(screen)
                OutputManager.shared.deliver(image: image, scale: screen.backingScaleFactor)
            } catch {
                report(error)
            }
            finish()
        }
    }

    private func captureArea(forText: Bool) {
        Task {
            do {
                let snapshots = try await CaptureEngine.shared.snapshot(screens: NSScreen.screens)
                let hint = forText
                    ? "Select text to copy  ·  Esc to cancel"
                    : "Drag to capture  ·  Shift = square  ·  Space = move  ·  Esc to cancel"
                let session = AreaSelectionSession(snapshots: snapshots, hint: hint) { [weak self] result in
                    self?.areaSession = nil
                    self?.handleArea(result, forText: forText)
                }
                areaSession = session
                session.begin()
            } catch {
                report(error)
                finish()
            }
        }
    }

    private func handleArea(_ result: AreaSelectionSession.Result, forText: Bool) {
        guard case let .area(rect, snapshot) = result, let image = snapshot.crop(globalRect: rect) else {
            finish()
            return
        }
        if forText {
            Notifier.showToast("Recognizing text…", symbol: "text.viewfinder", duration: nil)
            Task {
                do {
                    let start = Date()
                    let text = try await TextRecognizer.recognize(image)
                    Logger.shared.log(String(format: "Text capture: %d characters from %d×%d px in %.2f s",
                                             text.count, image.width, image.height, Date().timeIntervalSince(start)))
                    if text.isEmpty {
                        Notifier.showToast("No text found", symbol: "text.magnifyingglass")
                    } else {
                        OutputManager.shared.copyText(text)
                        OutputManager.shared.playSound(named: "Grab")
                        let preview = text.replacingOccurrences(of: "\n", with: " ")
                        Notifier.showToast("Copied: \(preview.prefix(60))\(preview.count > 60 ? "…" : "")", symbol: "text.viewfinder", duration: 3)
                    }
                } catch {
                    Logger.shared.error("Text recognition failed: \(error)")
                    Notifier.hideToast()
                    Notifier.showError("Text recognition failed: \(error.localizedDescription)")
                }
                finish()
            }
        } else {
            OutputManager.shared.deliver(image: image, scale: snapshot.scale)
            finish()
        }
    }

    private func captureWindow() {
        let session = WindowPickerSession { [weak self] window in
            guard let self else { return }
            self.windowSession = nil
            guard let window else { self.finish(); return }
            Task {
                do {
                    let (image, scale) = try await CaptureEngine.shared.captureWindow(id: window.id)
                    OutputManager.shared.deliver(image: image, scale: scale)
                } catch {
                    self.report(error)
                }
                self.finish()
            }
        }
        windowSession = session
        session.begin()
    }

    private func selectRecordingArea() {
        Task {
            do {
                let snapshots = try await CaptureEngine.shared.snapshot(screens: NSScreen.screens)
                let session = AreaSelectionSession(
                    snapshots: snapshots,
                    hint: "Drag to record an area  ·  Click to record the whole screen  ·  Esc to cancel",
                    allowClickForWholeScreen: true
                ) { [weak self] result in
                    guard let self else { return }
                    self.areaSession = nil
                    switch result {
                    case .cancelled:
                        self.finish()
                    case let .area(rect, snapshot):
                        self.finish()
                        Task { await ScreenRecorder.shared.start(screen: snapshot.screen, rect: rect) }
                    case let .wholeScreen(snapshot):
                        self.finish()
                        Task { await ScreenRecorder.shared.start(screen: snapshot.screen, rect: nil) }
                    }
                }
                areaSession = session
                session.begin()
            } catch {
                report(error)
                finish()
            }
        }
    }

    private func selectScrollingArea() {
        Task {
            do {
                let snapshots = try await CaptureEngine.shared.snapshot(screens: NSScreen.screens)
                let session = AreaSelectionSession(
                    snapshots: snapshots,
                    hint: "Select the part of the window that scrolls  ·  Esc to cancel"
                ) { [weak self] result in
                    guard let self else { return }
                    self.areaSession = nil
                    guard case let .area(rect, snapshot) = result else {
                        self.finish()
                        return
                    }
                    self.isBusy = false
                    Task { await ScrollCaptureController.shared.start(screen: snapshot.screen, rect: rect) }
                }
                areaSession = session
                session.begin()
            } catch {
                report(error)
                finish()
            }
        }
    }

    // MARK: Helpers

    private func report(_ error: Error) {
        if (error as? CaptureError) == .permissionDenied {
            Notifier.showPermissionHelp()
        } else {
            Notifier.showError("Capture failed: \(error.localizedDescription)")
        }
    }

    private func finish() {
        isBusy = false
    }

}

/// Big translucent 3-2-1 countdown in the middle of the screen. Esc cancels.
@MainActor
final class CountdownHUD {
    private let panel: OverlayPanel
    private let label = NSTextField(labelWithString: "")
    private var remaining: Int
    private var timer: Timer?
    private let completion: (Bool) -> Void

    init(seconds: Int, completion: @escaping (Bool) -> Void) {
        remaining = seconds
        self.completion = completion
        let screen = NSScreen.withMouse ?? NSScreen.main ?? NSScreen.screens.first
        let size: CGFloat = 160
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        panel = OverlayPanel(frame: frame)
        panel.setFrame(NSRect(x: frame.midX - size / 2, y: frame.midY - size / 2, width: size, height: size), display: false)
        panel.ignoresMouseEvents = true

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 28
        label.font = .monospacedDigitSystemFont(ofSize: 80, weight: .bold)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: (size - 100) / 2, width: size, height: 100)
        bg.addSubview(label)
        panel.contentView = bg
        ChromeWindows.register(panel)
        panel.onKeyDown = { [weak self] event in
            guard event.keyCode == 53 else { return false }
            self?.end(cancelled: true)
            return true
        }
    }

    func start() {
        label.stringValue = "\(remaining)"
        panel.orderFrontRegardless()
        panel.makeKey()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        remaining -= 1
        if remaining <= 0 {
            end(cancelled: false)
        } else {
            label.stringValue = "\(remaining)"
            OutputManager.shared.playSound(named: "Tink")
        }
    }

    private func end(cancelled: Bool) {
        timer?.invalidate()
        timer = nil
        panel.onKeyDown = nil
        panel.orderOut(nil)
        // Let the HUD disappear from screen before capturing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.completion(cancelled) }
    }
}
