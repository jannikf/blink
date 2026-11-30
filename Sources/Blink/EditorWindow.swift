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

        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = document.sourceItem?.fileURL.lastPathComponent ?? "Blink Editor"
        window.minSize = NSSize(width: 880, height: 560)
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
        let chrome = NSSize(width: EditorRootView.sidebarWidth + 80, height: 90)
        let size = NSSize(width: min(max(imagePoints.width + chrome.width, 880), vf.width * 0.9),
                          height: min(max(imagePoints.height + chrome.height, 600), vf.height * 0.9))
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
    static let sidebarWidth: CGFloat = 264

    @ObservedObject var document: EditorDocument
    let canvas: EditorCanvasView
    let actions: EditorActions

    var body: some View {
        HStack(spacing: 0) {
            EditorSidebar(document: document, actions: actions)
                .frame(width: Self.sidebarWidth)
            Divider()
            ZStack(alignment: .bottomTrailing) {
                CanvasRepresentable(canvas: canvas)
                ZoomControl(zoom: canvas.zoomState, canvas: canvas)
                    .padding(14)
            }
            .ignoresSafeArea()
        }
        .tint(BlinkTheme.accent)
        .background(BlinkTheme.surface)
        .ignoresSafeArea()
    }
}

private struct EditorSidebar: View {
    @ObservedObject var document: EditorDocument
    let actions: EditorActions

    private let palette: [(NSColor, String)] = [
        (.systemRed, "Red"), (.systemOrange, "Orange"), (.systemYellow, "Yellow"), (.systemGreen, "Green"),
        (NSColor(hex: 0x2EC4B6), "Teal"), (.systemBlue, "Blue"), (.systemPurple, "Purple"), (.systemPink, "Pink"),
        (.black, "Black"), (.white, "White"),
    ]

    /// The tool whose settings are shown: the selected annotation's kind, or the current tool.
    private var styleTool: EditorTool {
        guard let selected = document.selected else { return document.tool }
        switch selected.kind {
        case .arrow: return .arrow
        case .line: return .line
        case .rectangle: return .rectangle
        case .ellipse: return .ellipse
        case .pen: return .pen
        case .highlighter: return .highlighter
        case .text: return .text
        case .counter: return .counter
        case .blur: return .blur
        case .pixelate: return .pixelate
        case .redact: return .redact
        case .spotlight: return .spotlight
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    tools
                    style
                    if document.selected != nil { selectionActions }
                    if document.tool == .crop || document.crop != nil { cropSection }
                    backgroundSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 40)       // clear the window buttons
                .padding(.bottom, 16)
            }
            Divider()
            footer
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: 10) {
            BlinkBadge(size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Annotate").font(.system(size: 15, weight: .bold))
                Text(document.sourceItem?.fileURL.lastPathComponent ?? "Untitled")
                    .font(.system(size: 11))
                    .foregroundStyle(BlinkTheme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
            Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .buttonStyle(.borderless).disabled(!document.canUndo).help("Undo (⌘Z)")
                .keyboardShortcut("z", modifiers: .command)
            Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .buttonStyle(.borderless).disabled(!document.canRedo).help("Redo (⇧⌘Z)")
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }

    private var tools: some View {
        SidebarSection("Tools") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(EditorTool.allCases) { tool in
                    let selected = document.tool == tool
                    Button {
                        document.tool = tool
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tool.symbol)
                                .font(.system(size: 16, weight: .medium))
                                .frame(height: 20)
                            Text(tool.name)
                                .font(.system(size: 10, weight: .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .foregroundStyle(selected ? BlinkTheme.aubergine : Color.primary)
                        .background(selected ? BlinkTheme.lavender : BlinkTheme.workspace.opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(tool.title)
                    .accessibilityLabel(tool.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    @ViewBuilder private var style: some View {
        let tool = styleTool
        SidebarSection(document.selected != nil ? "Selected \(tool.name.lowercased())" : tool.name) {
            VStack(alignment: .leading, spacing: 14) {
                if let hint = tool.hint, document.selected == nil {
                    Text(hint)
                        .font(.system(size: 12))
                        .foregroundStyle(BlinkTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if tool.usesColor { colorGrid }
                if tool.usesStroke {
                    LabeledSlider(title: tool == .highlighter ? "Width" : "Line width", value: binding(\.strokeWidth),
                                  range: 1...20, step: 1, unit: "pt")
                }
                if tool.usesFill {
                    Toggle("Filled", isOn: binding(\.filled))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                if tool.usesTextSize {
                    LabeledSlider(title: tool == .counter ? "Size" : "Text size", value: binding(\.fontSize),
                                  range: 10...72, step: 1, unit: "pt")
                }
            }
        }
    }

    @ViewBuilder private var colorGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 8), count: 6), alignment: .leading, spacing: 8) {
            ForEach(palette, id: \.1) { color, name in
                let selected = document.color.usingColorSpace(.sRGB) == color.usingColorSpace(.sRGB)
                Button {
                    document.color = color
                    document.applyStyleToSelection()
                } label: {
                    Circle()
                        .fill(Color(nsColor: color))
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.2)) }
                        .padding(3)
                        .overlay { Circle().strokeBorder(selected ? BlinkTheme.accent : .clear, lineWidth: 2) }
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        ColorPicker("Custom color", selection: Binding(
            get: { Color(nsColor: document.color) },
            set: { document.color = NSColor($0); document.applyStyleToSelection() }
        ))
        .font(.system(size: 12))
        .help("Pick any color")
    }

    private var selectionActions: some View {
        SidebarSection("Arrange") {
            HStack(spacing: 6) {
                SidebarIconButton(symbol: "plus.square.on.square", title: "Duplicate") { document.duplicateSelected() }
                    .keyboardShortcut("d", modifiers: .command)
                SidebarIconButton(symbol: "square.3.layers.3d.top.filled", title: "To Front") { document.bringSelectedToFront() }
                    .keyboardShortcut("]", modifiers: .command)
                SidebarIconButton(symbol: "square.3.layers.3d.bottom.filled", title: "To Back") { document.sendSelectedToBack() }
                    .keyboardShortcut("[", modifiers: .command)
                SidebarIconButton(symbol: "trash", title: "Delete", role: .destructive) { document.deleteSelected() }
            }
        }
    }

    private var cropSection: some View {
        SidebarSection("Crop") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Aspect ratio", selection: $document.cropAspect) {
                    ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if document.crop != nil {
                    Button("Reset Crop") { document.setCrop(nil) }
                        .controlSize(.small)
                }
            }
        }
    }

    private var backgroundSection: some View {
        SidebarSection("Background") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Add background", isOn: $document.background.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                if document.background.enabled {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                        ForEach(EditorBackground.styles.indices, id: \.self) { index in
                            let style = EditorBackground.styles[index]
                            let selected = document.background.style == index
                            Button {
                                document.background.style = index
                            } label: {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(LinearGradient(colors: style.colors.map { Color(nsColor: $0) },
                                                         startPoint: .bottomLeading, endPoint: .topTrailing))
                                    .frame(height: 28)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(selected ? BlinkTheme.accent : Color.primary.opacity(0.15), lineWidth: selected ? 2 : 1)
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(style.name)
                            .accessibilityLabel(style.name)
                        }
                    }
                    LabeledSlider(title: "Padding", value: $document.background.padding, range: 0...160, step: 4, unit: "pt")
                    LabeledSlider(title: "Corners", value: $document.background.cornerRadius, range: 0...40, step: 1, unit: "pt")
                    Toggle("Shadow", isOn: $document.background.shadow)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            HStack {
                let size = document.outputSize
                Text(verbatim: "\(Int(size.width)) × \(Int(size.height)) px")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(BlinkTheme.secondaryText)
                Spacer()
                ShareButton(action: actions.share)
                    .frame(width: 30, height: 24)
                    .help("Share")
                Button { actions.pin() } label: { Image(systemName: "pin") }
                    .help("Pin on top of other windows")
            }
            HStack(spacing: 8) {
                Button { actions.copy() } label: { Label("Copy", systemImage: "doc.on.doc").frame(maxWidth: .infinity) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .help("Copy to clipboard (⇧⌘C)")
                Button { actions.save() } label: { Text("Save").frame(maxWidth: .infinity) }
                    .keyboardShortcut("s", modifiers: .command)
                    .help("Save (⌘S)")
                Button { actions.saveAs() } label: { Text("Save As…").frame(maxWidth: .infinity) }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            }
            Button { actions.done() } label: { Text("Done").fontWeight(.semibold).frame(maxWidth: .infinity) }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help("Save, copy to clipboard and close (⌘↩)")
        }
        .padding(16)
    }

    private func binding<T>(_ keyPath: ReferenceWritableKeyPath<EditorDocument, T>) -> Binding<T> {
        Binding(get: { document[keyPath: keyPath] },
                set: { document[keyPath: keyPath] = $0; document.applyStyleToSelection() })
    }
}

private struct SidebarSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(BlinkTheme.secondaryText)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: CGFloat
    let range: ClosedRange<CGFloat>
    let step: CGFloat
    let unit: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12))
                Spacer()
                Text("\(Int(value)) \(unit)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(BlinkTheme.secondaryText)
            }
            Slider(value: $value, in: range, step: step)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

private struct SidebarIconButton: View {
    let symbol: String
    let title: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 14))
                Text(title).font(.system(size: 9, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .foregroundStyle(role == .destructive ? Color.red : Color.primary)
            .background(BlinkTheme.workspace.opacity(0.6), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }
}

private struct ZoomControl: View {
    @ObservedObject var zoom: CanvasZoomState
    let canvas: EditorCanvasView

    var body: some View {
        HStack(spacing: 2) {
            button("minus", "Zoom out (⌘−)") { canvas.zoomOut() }
                .keyboardShortcut("-", modifiers: .command)
            Button { canvas.zoomToActualSize() } label: {
                Text("\(zoom.percent)%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .frame(minWidth: 48)
            }
            .buttonStyle(.plain)
            .help("Actual size (⌘1)")
            .keyboardShortcut("1", modifiers: .command)
            button("plus", "Zoom in (⌘+)") { canvas.zoomIn() }
                .keyboardShortcut("=", modifiers: .command)
            Divider().frame(height: 16)
            button("arrow.up.left.and.down.right.magnifyingglass", "Zoom to fit (⌘0)") { canvas.zoomToFit() }
                .keyboardShortcut("0", modifiers: .command)
                .opacity(zoom.isFit ? 0.4 : 1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.1)) }
    }

    private func button(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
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
