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

    /// - Parameter duration: seconds before it fades; `nil` keeps it until the next toast
    ///   (or `hideToast()`), for work in progress.
    static func showToast(_ text: String, symbol: String = "checkmark.circle.fill", duration: TimeInterval? = 1.8) {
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
        if let duration { DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work) }
    }

    static func hideToast() {
        toastWork?.cancel()
        toastWork = nil
        toastPanel?.orderOut(nil)
        toastPanel = nil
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

    /// Newest first; the newest sits at the bottom of the stack and older ones move up.
    private var panels: [PreviewPanel] = []
    private let maxUnpinned = 4
    private let spacing: CGFloat = 12

    func show(_ item: CaptureItem) {
        guard let thumb = HistoryStore.shared.thumbnail(for: item, maxPixel: 600) else { return }
        let panel = PreviewPanel(item: item, thumbnail: thumb, manager: self)
        panels.insert(panel, at: 0)
        // Make room: drop the oldest unpinned previews first, pinned ones only if the stack
        // would no longer fit on screen.
        while panels.filter({ !$0.isPinned }).count > maxUnpinned,
              let oldest = panels.last(where: { !$0.isPinned && $0 !== panel }) {
            dismiss(oldest, animated: false, relayout: false)
        }
        let available = (NSScreen.withMouse?.visibleFrame.height ?? 800) - 36
        while stackHeight > available,
              let oldest = panels.last(where: { !$0.isPinned && $0 !== panel }) ?? panels.last(where: { $0 !== panel }) {
            dismiss(oldest, animated: false, relayout: false)
        }
        layout(animated: true, newPanel: panel)
        panel.scheduleDismiss(after: Settings.previewDuration)
    }

    private var stackHeight: CGFloat {
        panels.reduce(0) { $0 + $1.frame.height } + spacing * CGFloat(max(panels.count - 1, 0))
    }

    /// Before a new capture: clear the temporary previews but keep the pinned ones.
    func dismissUnpinned() { panels.filter { !$0.isPinned }.forEach { dismiss($0, animated: false) } }

    func pinChanged(_ panel: PreviewPanel) { layout(animated: true, newPanel: nil) }

    func dismiss(_ panel: PreviewPanel, animated: Bool = true, relayout: Bool = true) {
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
        if relayout { layout(animated: animated, newPanel: nil) }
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
            y += size.height + spacing
        }
    }
}

final class PreviewPanel: NSPanel {
    var item: CaptureItem { didSet { previewView.item = item } }
    /// Pinned previews stay (dimmed) on the right until closed; hovering for 3 s pins.
    private(set) var isPinned = false
    static let hoverToPinDelay: TimeInterval = 3
    static let pinnedOpacity: CGFloat = 0.55
    private weak var manager: PreviewManager?
    private var dismissWork: DispatchWorkItem?
    private var pinWork: DispatchWorkItem?
    private var hovering = false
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
        guard !isPinned else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isPinned else { return }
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
        self.hovering = hovering
        if hovering {
            cancelDismiss()
            fade(to: 1)
            if !isPinned && item.kind == .image { startPinCountdown() }
        } else {
            cancelPinCountdown()
            if isPinned { fade(to: Self.pinnedOpacity) } else { scheduleDismiss(after: 2.5) }
        }
    }

    @MainActor private func startPinCountdown() {
        cancelPinCountdown()
        previewView.showPinProgress(duration: Self.hoverToPinDelay)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.setPinned(true) }
        }
        pinWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverToPinDelay, execute: work)
    }

    @MainActor private func cancelPinCountdown() {
        pinWork?.cancel()
        pinWork = nil
        previewView.hidePinProgress()
    }

    @MainActor func setPinned(_ pinned: Bool) {
        guard pinned != isPinned else { return }
        isPinned = pinned
        cancelPinCountdown()
        previewView.setPinned(pinned)
        if pinned {
            cancelDismiss()
            if !hovering { fade(to: Self.pinnedOpacity) }
        } else if !hovering {
            fade(to: 1)
            scheduleDismiss(after: 2.5)
        }
        manager?.pinChanged(self)
    }

    @MainActor private func fade(to alpha: CGFloat) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            animator().alphaValue = alpha
        }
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
            setPinned(!isPinned)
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
    private var pinButton: NSButton!
    private let pinRing = PinProgressRing()
    private let pinnedBadge = NSImageView()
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
        pinnedBadge.frame = NSRect(x: bounds.maxX - 30, y: bounds.maxY - 30, width: 22, height: 22)
    }

    /// A ring around the pin button that fills while the pointer rests on the preview.
    func showPinProgress(duration: TimeInterval) { pinRing.start(duration: duration) }

    func hidePinProgress() { pinRing.stop() }

    func setPinned(_ pinned: Bool) {
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: pinned ? "Unpin" : "Pin")
        pinButton.contentTintColor = pinned ? BlinkLogo.mint : .white
        pinButton.toolTip = pinned ? "Unpin" : "Pin (or rest the pointer here for 3 seconds)"
        pinnedBadge.isHidden = !pinned
        layer?.borderColor = (pinned ? BlinkLogo.mint.withAlphaComponent(0.8) : NSColor.white.withAlphaComponent(0.25)).cgColor
        layer?.borderWidth = pinned ? 2 : 1
    }

    private func makeButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let button = CircleIconButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                                      target: self, action: action)
        button.isBordered = false
        button.contentTintColor = .white
        button.toolTip = tip
        button.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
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
        let pin = makeButton("pin", "Pin (or rest the pointer here for 3 seconds)", #selector(pinTapped))
        pinButton = pin

        pinnedBadge.image = NSImage(systemSymbolName: "pin.circle.fill", accessibilityDescription: "Pinned")
        pinnedBadge.symbolConfiguration = .init(pointSize: 18, weight: .semibold).applying(.init(paletteColors: [BlinkLogo.aubergine, BlinkLogo.mint]))
        pinnedBadge.isHidden = true
        addSubview(pinnedBadge, positioned: .below, relativeTo: overlay)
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
        // The countdown ring sits on top of the pin button, centred on it by constraints.
        pinRing.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(pinRing)
        NSLayoutConstraint.activate([
            pinRing.centerXAnchor.constraint(equalTo: pin.centerXAnchor),
            pinRing.centerYAnchor.constraint(equalTo: pin.centerYAnchor),
            pinRing.widthAnchor.constraint(equalToConstant: 32),
            pinRing.heightAnchor.constraint(equalToConstant: 32),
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

    /// Zoom only on purpose: pinch, or ⌘-scroll. Plain scrolling over a pin does nothing, and
    /// momentum after a flick is ignored, so a trackpad swipe can't send the window flying.
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command), event.momentumPhase == [] else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.05)
        zoom(by: 1 + max(-0.1, min(0.1, delta)), around: NSEvent.mouseLocation)
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + max(-0.2, min(0.2, event.magnification)), around: NSEvent.mouseLocation)
    }

    /// Resizes around `anchor` (screen coordinates), keeping the point under the pointer still.
    private func zoom(by factor: CGFloat, around anchor: NSPoint) {
        let f = frame
        let maxWidth = min(4000, (screen?.visibleFrame.width ?? 4000) * 1.5)
        let newWidth = min(max(f.width * factor, 60), maxWidth)
        let newHeight = newWidth * aspect
        let ratio = newWidth / f.width
        let ax = min(max(anchor.x, f.minX), f.maxX), ay = min(max(anchor.y, f.minY), f.maxY)
        let newFrame = NSRect(x: ax - (ax - f.minX) * ratio, y: ay - (ay - f.minY) * ratio, width: newWidth, height: newHeight)
        setFrame(newFrame, display: true)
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
        toolTip = "Drag to move · pinch or ⌘-scroll to zoom · double-click or Esc to close · right-click for options"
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

/// A ring that fills clockwise from 12 o'clock over a given duration. Ignores clicks, so the
/// button underneath keeps working.
final class PinProgressRing: NSView {
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        layer = CALayer()          // layer-hosting: we own the geometry
        wantsLayer = true
        for shape in [track, ring] {
            shape.fillColor = nil
            shape.lineWidth = 2.5
            shape.lineCap = .round
            layer?.addSublayer(shape)
        }
        track.strokeColor = NSColor.white.withAlphaComponent(0.25).cgColor
        ring.strokeColor = BlinkLogo.mint.cgColor
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let bounds = self.bounds
        let path = CGMutablePath()
        let radius = min(bounds.width, bounds.height) / 2 - 1.5
        // Layer coordinates are y-up: start at the top and go clockwise.
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        for shape in [track, ring] {
            shape.frame = bounds
            shape.path = path
        }
    }

    func start(duration: TimeInterval) {
        isHidden = false
        ring.removeAllAnimations()
        let fill = CABasicAnimation(keyPath: "strokeEnd")
        fill.fromValue = 0
        fill.toValue = 1
        fill.duration = duration
        fill.timingFunction = CAMediaTimingFunction(name: .linear)
        ring.strokeEnd = 1
        ring.add(fill, forKey: "fill")
    }

    func stop() {
        ring.removeAllAnimations()
        isHidden = true
    }
}

/// A borderless icon button on a dark circle. The circle is drawn here, centred in the bounds,
/// rather than styled on the button's layer (whose geometry AppKit manages and may not match).
final class CircleIconButton: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let d = min(bounds.width, bounds.height)
        let circle = NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
        NSColor.black.withAlphaComponent(isHighlighted ? 0.75 : 0.55).setFill()
        NSBezierPath(ovalIn: circle).fill()
        super.draw(dirtyRect)
    }
}
