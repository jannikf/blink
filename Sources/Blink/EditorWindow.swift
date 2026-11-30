import Cocoa
import SwiftUI

@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [EditorWindowController] = []

    let editorDocument: EditorDocument
    private let canvas: EditorCanvasView

    static func open(item: CaptureItem) {
        if let existing = open.first(where: { $0.editorDocument.sourceItem?.id == item.id }) {
            existing.show()
            return
        }
        guard let (image, fileScale) = ImageIOHelpers.load(url: item.fileURL) else {
            Notifier.showError("Could not open \(item.fileURL.lastPathComponent).")
            return
        }
        let scale = item.scale > 0 ? CGFloat(item.scale) : fileScale
        present(EditorDocument(image: image, scale: scale, item: item))
    }

    static func open(image: CGImage, scale: CGFloat) {
        present(EditorDocument(image: image, scale: scale, item: nil))
    }

    private static func present(_ document: EditorDocument) {
        let controller = EditorWindowController(document: document)
        open.append(controller)
        controller.show()
    }

    private init(document: EditorDocument) {
        self.editorDocument = document
        self.canvas = EditorCanvasView(document: document)

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = false
        window.title = document.sourceItem?.fileURL.lastPathComponent ?? "Blink Editor"
        window.minSize = NSSize(width: 760, height: 460)
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self

        let root = EditorRootView(document: document, canvas: canvas, actions: EditorActions(
            copy: { [weak self] in self?.copyFlattened() },
            save: { [weak self] in self?.save() },
            saveAs: { [weak self] in self?.saveAs() },
            pin: { [weak self] in self?.pin() },
            share: { [weak self] view in self?.share(from: view) },
            done: { [weak self] in self?.done() }
        ))
        window.contentView = NSHostingView(rootView: root)

        // Size to the image (in points), within 85% of the screen.
        let vf = (NSScreen.withMouse ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let imagePoints = NSSize(width: CGFloat(document.baseImage.width) / document.scale,
                                 height: CGFloat(document.baseImage.height) / document.scale)
        let chrome = NSSize(width: 60, height: 150)
        let size = NSSize(width: min(max(imagePoints.width + chrome.width, 760), vf.width * 0.85),
                          height: min(max(imagePoints.height + chrome.height, 460), vf.height * 0.85))
        window.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height), display: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        AppActivation.windowWillShow()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
    }

    // MARK: Actions

    private func flattened() -> CGImage? {
        canvas.commitText()
        return editorDocument.flattened()
    }

    func copyFlattened() {
        guard let image = flattened() else { return }
        OutputManager.shared.copyImage(image, scale: editorDocument.scale)
        Notifier.showToast("Copied to clipboard", symbol: "doc.on.clipboard")
    }

    /// Writes back to the original file (same format) or creates a new capture.
    @discardableResult
    func save() -> Bool {
        guard let image = flattened() else { return false }
        // The file may have been moved since the editor opened (e.g. "Save to Folder").
        let current = editorDocument.sourceItem.flatMap { src in HistoryStore.shared.items.first { $0.id == src.id } } ?? editorDocument.sourceItem
        if var item = current, item.kind == .image {
            let ext = item.fileURL.pathExtension.lowercased()
            let format: ImageFormat = ext == "jpg" || ext == "jpeg" ? .jpeg : (ext == "heic" ? .heic : .png)
            guard let data = ImageIOHelpers.encode(image, format: format, scale: editorDocument.scale) else { return false }
            do {
                try data.write(to: item.fileURL, options: .atomic)
            } catch {
                Notifier.showError("Could not save: \(error.localizedDescription)")
                return false
            }
            item.pixelWidth = image.width
            item.pixelHeight = image.height
            HistoryStore.shared.update(item)
            HistoryStore.shared.invalidateThumbnail(for: item.fileURL)
            editorDocument.markSaved(item: item)
            Notifier.showToast("Saved \(item.fileURL.lastPathComponent)", symbol: "checkmark.circle.fill")
        } else {
            guard let data = ImageIOHelpers.encode(image, format: Settings.imageFormat, scale: editorDocument.scale) else { return false }
            let url = Settings.uniqueOutputURL(fileExtension: Settings.imageFormat.fileExtension)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                Notifier.showError("Could not save: \(error.localizedDescription)")
                return false
            }
            let item = CaptureItem(id: UUID(), fileURL: url, date: Date(), kind: .image, pixelWidth: image.width,
                                   pixelHeight: image.height, scale: Double(editorDocument.scale))
            HistoryStore.shared.add(item)
            editorDocument.markSaved(item: item)
            window?.title = url.lastPathComponent
            Notifier.showToast("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill")
        }
        return true
    }

    func saveAs() {
        guard let image = flattened() else { return }
        let panel = NSSavePanel()
        panel.directoryURL = Settings.saveDirectory
        panel.nameFieldStringValue = editorDocument.sourceItem?.fileURL.deletingPathExtension().lastPathComponent ?? "Screenshot"
        let popup = NSPopUpButton()
        ImageFormat.allCases.forEach { popup.addItem(withTitle: $0.displayName) }
        popup.selectItem(withTitle: Settings.imageFormat.displayName)
        panel.accessoryView = popup
        panel.allowedContentTypes = [Settings.imageFormat.utType]
        popup.target = panel
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, var url = panel.url else { return }
                let format = ImageFormat.allCases[max(0, popup.indexOfSelectedItem)]
                url = url.deletingPathExtension().appendingPathExtension(format.fileExtension)
                guard let data = ImageIOHelpers.encode(image, format: format, scale: self.editorDocument.scale) else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    Notifier.showToast("Saved \(url.lastPathComponent)", symbol: "checkmark.circle.fill")
                } catch {
                    Notifier.showError("Could not save: \(error.localizedDescription)")
                }
            }
        }
    }

    func pin() {
        guard let image = flattened() else { return }
        PinManager.shared.pin(image: image, scale: editorDocument.scale)
    }

    func share(from view: NSView) {
        canvas.commitText()
        if editorDocument.isDirty || editorDocument.sourceItem == nil { _ = save() }
        guard let url = editorDocument.sourceItem?.fileURL else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Save (if needed), copy, close.
    func done() {
        canvas.commitText()
        if editorDocument.isDirty { guard save() else { return } }
        copyFlattened()
        editorDocument.markSaved(item: nil)
        window?.close()
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard editorDocument.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save your annotations?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        // Release on the next turn — we are inside the window's own -close.
        DispatchQueue.main.async { EditorWindowController.open.removeAll { $0 === self } }
        AppActivation.windowDidClose()
    }
}

struct EditorActions {
    let copy: () -> Void
    let save: () -> Void
    let saveAs: () -> Void
    let pin: () -> Void
    let share: (NSView) -> Void
    let done: () -> Void
}

// MARK: - SwiftUI chrome

struct EditorRootView: View {
    @ObservedObject var document: EditorDocument
    let canvas: EditorCanvasView
    let actions: EditorActions

    private let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple, .black, .white]

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            CanvasRepresentable(canvas: canvas)
            Divider()
            bottomBar
        }
        .background(BlinkTheme.surface)
        .tint(BlinkTheme.accent)
    }

    private var toolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(EditorTool.allCases) { tool in
                        let selected = document.tool == tool
                        Button {
                            document.tool = tool
                        } label: {
                            Image(systemName: tool.symbol)
                                .font(.system(size: 13, weight: .medium))
                                .frame(width: 32, height: 28)
                                .foregroundStyle(selected ? BlinkTheme.accent : .primary)
                                .background(selected ? BlinkTheme.highlight : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tool.title)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(tool.title)
                    }
                }
                .padding(3)
                .background(BlinkTheme.workspace, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(BlinkTheme.border)
                }

                Spacer()
                Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .accessibilityLabel("Undo").disabled(!document.canUndo).help("Undo (⌘Z)")
                Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .accessibilityLabel("Redo").disabled(!document.canRedo).help("Redo (⇧⌘Z)")
                Button { document.deleteSelected() } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Delete Selection")
                    .disabled(document.selectedID == nil).help("Delete selection (⌫)")
            }
            styleBar
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var styleBar: some View {
        HStack(spacing: 10) {
            Text(document.tool.title)
                .font(.callout.weight(.semibold))
                .frame(minWidth: 78, alignment: .leading)
            Divider().frame(height: 16)
            HStack(spacing: 5) {
                ForEach(palette, id: \.self) { color in
                    let selected = document.color == color
                    Button {
                        document.color = color
                        document.applyStyleToSelection()
                    } label: {
                        Circle()
                            .fill(Color(nsColor: color))
                            .frame(width: 15, height: 15)
                            .overlay { Circle().strokeBorder(Color.primary.opacity(0.18)) }
                            .padding(3)
                            .overlay {
                                Circle().strokeBorder(selected ? BlinkTheme.accent : .clear, lineWidth: 1.5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(colorName(color))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(colorName(color))
                }
                ColorPicker("Custom Color", selection: Binding(
                    get: { Color(nsColor: document.color) },
                    set: { document.color = NSColor($0); document.applyStyleToSelection() }
                ))
                .labelsHidden()
                .frame(width: 30)
            }
            Divider().frame(height: 16)
            Text("Size").font(.caption).foregroundStyle(.secondary)
            Picker("Size", selection: Binding(get: { document.strokeWidth }, set: { document.strokeWidth = $0; document.applyStyleToSelection() })) {
                Text("S").tag(CGFloat(2))
                Text("M").tag(CGFloat(4))
                Text("L").tag(CGFloat(7))
                Text("XL").tag(CGFloat(11))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 120)
            .help("Line width / text size")
            Spacer()
        }
    }

    private func colorName(_ color: NSColor) -> String {
        switch color {
        case .systemRed: return "Red"
        case .systemOrange: return "Orange"
        case .systemYellow: return "Yellow"
        case .systemGreen: return "Green"
        case .systemBlue: return "Blue"
        case .systemPurple: return "Purple"
        case .black: return "Black"
        case .white: return "White"
        default: return "Annotation color"
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            let rect = document.visibleRect
            Text(verbatim: "\(Int(rect.width)) × \(Int(rect.height)) px")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            if document.crop != nil {
                Button("Reset Crop") { document.setCrop(nil) }.controlSize(.small)
            }
            Spacer()
            ShareButton(action: actions.share)
                .frame(width: 32, height: 24)
                .help("Share")
            Button { actions.pin() } label: { Label("Pin", systemImage: "pin") }.help("Float on top of other windows")
            Button("Save As…") { actions.saveAs() }
            Button { actions.copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
                .keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Save") { actions.save() }
                .keyboardShortcut("s", modifiers: .command)
            Button("Done") { actions.done() }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("Save, copy to clipboard and close (⌘↩)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

private struct CanvasRepresentable: NSViewRepresentable {
    let canvas: EditorCanvasView
    func makeNSView(context: Context) -> EditorCanvasView { canvas }
    func updateNSView(_ nsView: EditorCanvasView, context: Context) {}
}

/// AppKit button so the share picker can anchor to a real NSView.
private struct ShareButton: NSViewRepresentable {
    let action: (NSView) -> Void

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")!,
                              target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        button.bezelStyle = .rounded
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) { context.coordinator.action = action }
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: (NSView) -> Void
        init(action: @escaping (NSView) -> Void) { self.action = action }
        @objc func tapped(_ sender: NSButton) { action(sender) }
    }
}
