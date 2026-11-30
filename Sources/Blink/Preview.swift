import Cocoa

/// Blink's own floating UI that must never appear in screenshots or recordings.
@MainActor
enum ChromeWindows {
    private static let table = NSHashTable<NSWindow>.weakObjects()

    static func register(_ window: NSWindow) { table.add(window) }

    static var windowNumbers: Set<CGWindowID> {
        Set(table.allObjects.filter { $0.windowNumber > 0 }.map { CGWindowID($0.windowNumber) })
    }
}

// MARK: - Toasts & errors

@MainActor
enum Notifier {
    private static var toastPanel: NSPanel?
    private static var toastWork: DispatchWorkItem?
    private static var alertVisible = false

    static func showToast(_ text: String, symbol: String = "checkmark.circle.fill") {
        toastWork?.cancel()
        toastPanel?.orderOut(nil)

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .controlAccentColor
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 18)

        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        let size = stack.fittingSize
        let width = min(max(size.width, 160), 520)

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = effect
        if let screen = NSScreen.withMouse {
            let vf = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: vf.midX - width / 2, y: vf.maxY - size.height - 24))
        }
        ChromeWindows.register(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        toastPanel = panel

        let work = DispatchWorkItem {
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; panel.animator().alphaValue = 0 }) {
                MainActor.assumeIsolated { panel.orderOut(nil) }
            }
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    /// Shows one alert at a time; further errors while one is visible are only logged.
    static func showError(_ message: String, file: String = #fileID, line: Int = #line) {
        Logger.shared.error(message, file: file, line: line)
        guard !alertVisible else { return }
        alertVisible = true
        // Not DispatchQueue.main.async: a modal loop running inside a GCD main-queue block stops
        // the main queue from draining (no hotkeys, no Tasks) until the alert is dismissed.
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = "Blink"
            alert.informativeText = message
            alert.alertStyle = .warning
            NSApp.activate()
            alert.runModal()
            alertVisible = false
        } }
    }

    /// Explains missing Screen Recording permission and offers to open System Settings.
    static func showPermissionHelp() {
        guard !alertVisible else { return }
        alertVisible = true
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated {
            let alert = NSAlert()
            alert.messageText = "Screen Recording permission needed"
            alert.informativeText = """
            Blink needs Screen Recording permission to take screenshots.

            Open System Settings → Privacy & Security → Screen & System Audio Recording, \
            turn on Blink, then click Relaunch Blink. macOS applies the permission only after a restart.

            Tip: if Blink is already listed and switched on but still can't capture, remove it with \
            the “–” button, then relaunch Blink and turn it on again.
            """
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Relaunch Blink")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                Permissions.requestScreenRecording()
                Permissions.openScreenRecordingSettings()
            case .alertSecondButtonReturn:
                alertVisible = false
                Permissions.relaunch()
                return
            default: break
            }
            alertVisible = false
        } }
    }
}

// MARK: - Floating preview thumbnails

@MainActor
final class PreviewManager {
    static let shared = PreviewManager()

    private var panels: [PreviewPanel] = []
    private let maxVisible = 4

    func show(_ item: CaptureItem) {
        guard let thumb = HistoryStore.shared.thumbnail(for: item, maxPixel: 600) else { return }
        let panel = PreviewPanel(item: item, thumbnail: thumb, manager: self)
        panels.insert(panel, at: 0)
        while panels.count > maxVisible { dismiss(panels.last!, animated: false) }
        layout(animated: true, newPanel: panel)
        panel.scheduleDismiss(after: Settings.previewDuration)
    }

    func dismiss(_ panel: PreviewPanel, animated: Bool = true) {
        guard let index = panels.firstIndex(where: { $0 === panel }) else { return }
        panels.remove(at: index)
        panel.cancelDismiss()
        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 0
                var f = panel.frame
                f.origin.x += 40
                panel.animator().setFrame(f, display: true)
            }) { MainActor.assumeIsolated { panel.orderOut(nil) } }
        } else {
            panel.orderOut(nil)
        }
        layout(animated: animated, newPanel: nil)
    }

    func dismissAll() { panels.forEach { dismiss($0, animated: false) } }

    func itemChanged(_ item: CaptureItem) {
        panels.filter { $0.item.id == item.id }.forEach { $0.item = item }
    }

    private func layout(animated: Bool, newPanel: PreviewPanel?) {
        guard let screen = NSScreen.withMouse else { return }
        let vf = screen.visibleFrame
        var y = vf.minY + 18
        for panel in panels {
            let size = panel.frame.size
            let target = NSRect(x: vf.maxX - size.width - 18, y: y, width: size.width, height: size.height)
            if panel === newPanel {
                panel.setFrame(target.offsetBy(dx: size.width + 30, dy: 0), display: false)
                panel.alphaValue = 1
                panel.orderFrontRegardless()
            }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().setFrame(target, display: true)
                }
            } else {
                panel.setFrame(target, display: true)
            }
            y += size.height + 12
        }
    }
}

final class PreviewPanel: NSPanel {
    var item: CaptureItem { didSet { previewView.item = item } }
    private weak var manager: PreviewManager?
    private var dismissWork: DispatchWorkItem?
    private let previewView: PreviewView

    @MainActor
    init(item: CaptureItem, thumbnail: NSImage, manager: PreviewManager) {
        self.item = item
        self.manager = manager
        let aspect = thumbnail.size.height / max(thumbnail.size.width, 1)
        let width: CGFloat = 220
        let height = min(max(width * aspect, 90), 220)
        previewView = PreviewView(item: item, thumbnail: thumbnail)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = previewView
        previewView.panel = self
        ChromeWindows.register(self)
    }

    override var canBecomeKey: Bool { false }

    @MainActor func scheduleDismiss(after seconds: Double) {
        cancelDismiss()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.manager?.dismiss(self)
            }
        }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func cancelDismiss() {
        dismissWork?.cancel()
        dismissWork = nil
    }

    @MainActor func hoverChanged(_ hovering: Bool) {
        if hovering { cancelDismiss() } else { scheduleDismiss(after: 2.5) }
    }

    @MainActor func perform(_ action: PreviewView.Action) {
        guard let manager else { return }
        switch action {
        case .close:
            manager.dismiss(self)
        case .copy:
            OutputManager.shared.copy(item: item)
            manager.dismiss(self)
        case .save:
            item = OutputManager.shared.saveToUserFolder(item)
            manager.dismiss(self)
        case .edit:
            manager.dismiss(self)
            if item.kind == .image {
                EditorWindowController.open(item: item)
            } else {
                NSWorkspace.shared.open(item.fileURL)
            }
        case .pin:
            manager.dismiss(self)
            PinManager.shared.pin(item: item)
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([item.fileURL])
            manager.dismiss(self)
        case .dragged:
            // We're inside the drag session callback of this panel's view — dismiss afterwards.
            DispatchQueue.main.async { manager.dismiss(self, animated: false) }
        }
    }
}

final class PreviewView: NSView, NSDraggingSource {
    enum Action { case close, copy, save, edit, pin, reveal, dragged }

    var item: CaptureItem { didSet { updateButtons() } }
    weak var panel: PreviewPanel?
    private let thumbnail: NSImage
    private let imageLayer = CALayer()
    private let overlay = NSView()
    private var saveButton: NSButton!
    private var mouseDownPoint: NSPoint?

    init(item: CaptureItem, thumbnail: NSImage) {
        self.item = item
        self.thumbnail = thumbnail
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        imageLayer.contents = thumbnail
        imageLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(imageLayer)
        setupOverlay()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        imageLayer.frame = bounds
        overlay.frame = bounds
    }

    private func makeButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                              target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = tip
        button.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        button.layer?.cornerRadius = 13
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 26), button.heightAnchor.constraint(equalToConstant: 26)])
        return button
    }

    private func setupOverlay() {
        overlay.wantsLayer = true
        overlay.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
        overlay.isHidden = true
        addSubview(overlay)

        let close = makeButton("xmark", "Close", #selector(closeTapped))
        let pin = makeButton("pin", "Pin to screen", #selector(pinTapped))
        let copy = makeButton("doc.on.doc", "Copy", #selector(copyTapped))
        saveButton = makeButton("square.and.arrow.down", "Save to folder", #selector(saveTapped))
        let reveal = makeButton("folder", "Show in Finder", #selector(revealTapped))
        let edit = makeButton(item.kind == .image ? "pencil.tip.crop.circle" : "play.fill",
                              item.kind == .image ? "Annotate" : "Open", #selector(editTapped))

        let top = NSStackView(views: [close, NSView(), pin])
        let bottom = NSStackView(views: [copy, saveButton, reveal, NSView(), edit])
        for stack in [top, bottom] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.spacing = 6
            overlay.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: overlay.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: overlay.trailingAnchor, constant: -8),
            ])
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: overlay.topAnchor, constant: 8),
            bottom.bottomAnchor.constraint(equalTo: overlay.bottomAnchor, constant: -8),
        ])
        if item.kind == .video { pin.isHidden = true }
        updateButtons()
    }

    private func updateButtons() {
        saveButton?.isHidden = !item.isInternal
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        overlay.isHidden = false
        MainActor.assumeIsolated { panel?.hoverChanged(true) }
    }

    override func mouseExited(with event: NSEvent) {
        overlay.isHidden = true
        MainActor.assumeIsolated { panel?.hoverChanged(false) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) { mouseDownPoint = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let p = event.locationInWindow
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        mouseDownPoint = nil
        let dragItem = NSDraggingItem(pasteboardWriter: item.fileURL as NSURL)
        dragItem.setDraggingFrame(bounds, contents: thumbnail)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard mouseDownPoint != nil else { return }
        mouseDownPoint = nil
        send(.edit)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { send(.dragged) }
    }

    private func send(_ action: Action) {
        MainActor.assumeIsolated { panel?.perform(action) }
    }

    @objc private func closeTapped() { send(.close) }
    @objc private func pinTapped() { send(.pin) }
    @objc private func copyTapped() { send(.copy) }
    @objc private func saveTapped() { send(.save) }
    @objc private func revealTapped() { send(.reveal) }
    @objc private func editTapped() { send(.edit) }
}

// MARK: - Pin to screen

@MainActor
final class PinManager {
    static let shared = PinManager()
    private var pins: [PinWindow] = []

    func pin(item: CaptureItem) {
        guard let (image, scale) = ImageIOHelpers.load(url: item.fileURL) else { return }
        pin(image: image, scale: scale)
    }

    func pin(image: CGImage, scale: CGFloat, at globalRect: NSRect? = nil) {
        let window = PinWindow(image: image, scale: scale, manager: self)
        if let globalRect {
            window.setFrame(globalRect, display: true)
        } else if let screen = NSScreen.withMouse {
            let vf = screen.visibleFrame
            var size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
            let fit = min(1, (vf.width * 0.6) / size.width, (vf.height * 0.6) / size.height)
            size = NSSize(width: size.width * fit, height: size.height * fit)
            window.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        pins.append(window)
        window.orderFrontRegardless()
    }

    func remove(_ window: PinWindow) {
        pins.removeAll { $0 === window }
    }

    func closeAll() {
        pins.forEach { $0.orderOut(nil) }
        pins.removeAll()
    }

    var count: Int { pins.count }
}

final class PinWindow: NSPanel {
    private let image: CGImage
    private let scale: CGFloat
    private weak var manager: PinManager?
    private let aspect: CGFloat

    @MainActor
    init(image: CGImage, scale: CGFloat, manager: PinManager) {
        self.image = image
        self.scale = scale
        self.manager = manager
        self.aspect = CGFloat(image.height) / CGFloat(max(image.width, 1))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .floating
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = NSSize(width: image.width, height: image.height)
        backgroundColor = .clear
        isOpaque = false

        let view = NSImageView()
        view.image = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        view.imageScaling = .scaleProportionallyUpOrDown
        view.wantsLayer = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        contentView = PinContentView(imageView: view, window: self)
        minSize = NSSize(width: 40, height: 40)
    }

    override var canBecomeKey: Bool { true }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { closePin() } else { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        zoom(by: 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.05))
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification) }

    private func zoom(by factor: CGFloat) {
        var f = frame
        let newWidth = min(max(f.width * factor, 40), 4000)
        let newHeight = newWidth * aspect
        f.origin.x -= (newWidth - f.width) / 2
        f.origin.y -= (newHeight - f.height) / 2
        f.size = NSSize(width: newWidth, height: newHeight)
        setFrame(f, display: true)
    }

    @objc func closePin() {
        orderOut(nil)
        // Release on the next turn: we may be inside this window's own mouseDown/keyDown.
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated { manager?.remove(self) } }
    }

    @objc func copyPin() { MainActor.assumeIsolated { OutputManager.shared.copyImage(image, scale: scale) } }

    @objc func editPin() {
        MainActor.assumeIsolated {
            EditorWindowController.open(image: image, scale: scale)
        }
        closePin()
    }

    @objc func setOpacity(_ sender: NSMenuItem) { alphaValue = CGFloat(sender.tag) / 100 }

    @objc func actualSize() {
        var f = frame
        let w = CGFloat(image.width) / scale
        f.origin.y += f.height - w * aspect
        f.size = NSSize(width: w, height: w * aspect)
        setFrame(f, display: true)
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copyPin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Annotate…", action: #selector(editPin), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Actual Size", action: #selector(actualSize), keyEquivalent: "").target = self
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for value in [100, 80, 60, 40] {
            let item = sub.addItem(withTitle: "\(value)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.tag = value
            item.target = self
            item.state = Int((alphaValue * 100).rounded()) == value ? .on : .off
        }
        opacity.submenu = sub
        menu.addItem(opacity)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(closePin), keyEquivalent: "").target = self
        return menu
    }
}

private final class PinContentView: NSView {
    private weak var pinWindow: PinWindow?

    init(imageView: NSImageView, window: PinWindow) {
        self.pinWindow = window
        super.init(frame: .zero)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        toolTip = "Drag to move · scroll to zoom · double-click or Esc to close · right-click for options"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { pinWindow?.closePin(); return }
        window?.makeKey()
        window?.performDrag(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? { pinWindow?.contextMenu() }
}
