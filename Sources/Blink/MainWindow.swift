import Cocoa
import SwiftUI
import UniformTypeIdentifiers

/// Switches between a pure menu-bar app and a regular app (Dock icon, menu bar, ⌘-Tab)
/// depending on whether any of our windows are open.
@MainActor
enum AppActivation {
    static func windowWillShow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
    }

    static func windowDidClose() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let anyVisible = NSApp.windows.contains {
                $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled)
            }
            if !anyVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }
}

/// Which page the main window shows. Shared so ⌘, and the menu bar can open Settings in it.
@MainActor
final class MainNavigation: ObservableObject {
    static let shared = MainNavigation()

    enum Page { case capture, settings }

    @Published var page: Page = .capture
    @Published var settingsTab: SettingsTab = .general
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    static let shared = MainWindowController()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Blink"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 640, height: 480)
        window.setFrameAutosaveName("BlinkMainWindow")
        window.contentView = NSHostingView(rootView: MainView())
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        if window.frame.origin == .zero { window.center() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        AppActivation.windowWillShow()
        HistoryStore.shared.refreshMissingFiles()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { MainNavigation.shared.settingsTab = tab }
        MainNavigation.shared.page = .settings
        show()
    }

    func windowWillClose(_ notification: Notification) { AppActivation.windowDidClose() }
}

// MARK: - Main view

struct MainView: View {
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var recorder = ScreenRecorder.shared
    @ObservedObject private var timeLapse = TimeLapseManager.shared
    @ObservedObject private var nav = MainNavigation.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var delay = 0
    @State private var hasPermission = Permissions.hasScreenRecording
    @State private var shortcutsVersion = 0

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                if nav.page == .settings {
                    SettingsView(tab: $nav.settingsTab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(BlinkTheme.workspace)
                        .transition(pageTransition(edge: .trailing))
                        .zIndex(1)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 26) {
                            if !hasPermission { permissionBanner }
                            if recorder.state == .recording { recordingBanner }
                            captureSection
                            recentSection
                        }
                        .frame(maxWidth: 1040)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                    }
                    .transition(pageTransition(edge: .leading))
                    .zIndex(0)
                }
            }
            .clipped()
            .animation(pageAnimation, value: nav.page)
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(BlinkTheme.workspace)
        .tint(BlinkTheme.accent)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasPermission = Permissions.hasScreenRecording
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.didChange)) { _ in shortcutsVersion += 1 }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            if !hasPermission { hasPermission = Permissions.hasScreenRecording }
        }
    }

    /// Settings pushes in from the right; the capture page eases out to the left (and back).
    /// With Reduce Motion on, both simply cross-fade.
    private var pageAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.9)
    }

    private func pageTransition(edge: Edge) -> AnyTransition {
        if reduceMotion { return .opacity }
        if edge == .trailing {
            return .move(edge: .trailing).combined(with: .opacity)
        }
        return .offset(x: -80).combined(with: .opacity)
    }

    private var header: some View {
        HStack(spacing: 11) {
            BlinkBadge(size: 36)
            Text("Blink")
                .font(.system(size: 23, weight: .bold))
                .tracking(-0.7)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                NSWorkspace.shared.open(Settings.saveDirectory)
            } label: {
                Label("Open Folder", systemImage: "folder")
            }
            Button {
                nav.page = nav.page == .settings ? .capture : .settings
            } label: {
                Label(nav.page == .settings ? "Done" : "Settings",
                      systemImage: nav.page == .settings ? "checkmark" : "gearshape")
                    .contentTransition(.symbolEffect(.replace))
                    .animation(pageAnimation, value: nav.page)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .frame(maxWidth: 1040)
        .padding(.horizontal, 28)
        .padding(.top, 35)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(BlinkTheme.surface)
    }

    private var permissionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Screen Recording permission is required").font(.headline)
                Text("Turn on Blink under Privacy & Security → Screen & System Audio Recording, then relaunch Blink. macOS applies the permission only after a restart.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings") {
                Permissions.requestScreenRecording()
                Permissions.openScreenRecordingSettings()
            }
            Button("Relaunch Blink") { Permissions.relaunch() }
                .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.4)))
    }

    private var recordingBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "record.circle.fill").foregroundStyle(.red).font(.title2)
            if let start = recorder.startDate {
                Text(timerInterval: start...Date.distantFuture, countsDown: false)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
            }
            Text("Recording…").foregroundStyle(.secondary)
            Spacer()
            Button("Stop Recording") { recorder.stop() }
                .buttonStyle(.borderedProminent)
                .tint(.red)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.red.opacity(0.1)))
    }

    private var captureSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Capture")
                    .font(.system(size: 27, weight: .semibold))
                    .tracking(-0.65)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Timer").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Picker("Timer", selection: $delay) {
                    Text("Off").tag(0)
                    Text("3 s").tag(3)
                    Text("5 s").tag(5)
                    Text("10 s").tag(10)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 176)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach([CaptureAction.area, .window, .fullScreen, .text, .recording]) { action in
                    let isRecording = action == .recording && recorder.state == .recording
                    CaptureTile(
                        title: isRecording ? "Stop Recording" : action.shortTitle,
                        detail: captureDetail(for: action),
                        symbol: isRecording ? "stop.circle.fill" : action.symbolName,
                        shortcut: ShortcutStore.shared.shortcut(for: action)?.displayString ?? "No shortcut",
                        warning: hotKeys.failedActions.contains(action),
                        featured: action == .area,
                        recording: action == .recording
                    ) {
                        CaptureCoordinator.shared.perform(action, delay: action == .recording ? 0 : delay)
                    }
                    .id("\(action.rawValue)-\(shortcutsVersion)")
                }
                CaptureTile(
                    title: timeLapse.state == .recording ? "Stop Time-Lapse" : (timeLapse.state == .processing ? "Saving…" : "Time-Lapse"),
                    detail: "Record at intervals",
                    symbol: "timelapse",
                    shortcut: timeLapse.state == .recording ? "\(timeLapse.frameCount) frames" : "Every \(formatInterval(Settings.timeLapseInterval))",
                    warning: false,
                    featured: false,
                    recording: timeLapse.state == .recording
                ) {
                    switch timeLapse.state {
                    case .idle: timeLapse.start()
                    case .recording: timeLapse.stop()
                    case .processing: break
                    }
                }
                .disabled(timeLapse.state == .processing)
            }
        }
    }

    private func captureDetail(for action: CaptureAction) -> String {
        switch action {
        case .area: return "Drag to select a region"
        case .window: return "Pick a single window"
        case .fullScreen: return "Capture an entire display"
        case .text: return "Copy text from the screen"
        case .recording: return "Record a screen or region"
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent Captures")
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.35)
                    .accessibilityAddTraits(.isHeader)
                if !history.items.isEmpty {
                    Text("\(history.items.count)")
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(BlinkTheme.highlight, in: Capsule())
                }
                Spacer()
                if !history.items.isEmpty {
                    Menu {
                        Button("Clear History", role: .destructive) { history.clear() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 30)
                }
            }
            if history.items.isEmpty {
                VStack(spacing: 5) {
                    Text("No captures yet").font(.headline)
                    Text("Take a screenshot or record your screen to start your history.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
                .padding(.vertical, 30)
                .frame(maxWidth: .infinity)
                .background(BlinkTheme.highlight, in: RoundedRectangle(cornerRadius: 16))
                .overlay {
                    RoundedRectangle(cornerRadius: 16).strokeBorder(BlinkTheme.border)
                }
            } else {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(history.items) { item in
                        HistoryTile(item: item, revision: history.revision)
                    }
                }
            }
        }
    }

    private func formatInterval(_ s: Double) -> String { s < 60 ? "\(Int(s)) s" : "\(Int(s / 60)) min" }
}

private struct CaptureTile: View {
    let title: String
    let detail: String
    let symbol: String
    let shortcut: String
    let warning: Bool
    let featured: Bool
    let recording: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 5) {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 35, height: 35)
                        .background(iconBackground, in: RoundedRectangle(cornerRadius: 9))
                    Spacer(minLength: 0)
                    if warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(featured ? BlinkTheme.aubergine : Color.orange)
                    }
                    Text(shortcut)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .foregroundStyle(featured ? BlinkTheme.aubergine : .secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(featured ? Color.white.opacity(0.33) : BlinkTheme.workspace, in: RoundedRectangle(cornerRadius: 5))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(featured ? BlinkTheme.aubergine : .primary)
                    Text(detail)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(featured ? BlinkTheme.aubergine : .secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 13))
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(hovering && isEnabled ? iconColor : (featured ? .clear : BlinkTheme.border))
            }
            .contentShape(RoundedRectangle(cornerRadius: 13))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.65)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(shortcut)
        .accessibilityHint(warning ? "Shortcut is already in use." : detail)
        .help(warning ? "This shortcut is already in use. Change it in Settings → Shortcuts." : detail)
    }

    private var iconColor: Color {
        if featured { return BlinkTheme.aubergine }
        return recording ? .red : BlinkTheme.accent
    }

    private var iconBackground: Color {
        if featured { return .white.opacity(0.4) }
        return recording ? .red.opacity(0.10) : BlinkTheme.highlight
    }

    private var background: Color {
        if featured { return BlinkTheme.lavender }
        return hovering && isEnabled ? BlinkTheme.highlight : BlinkTheme.surface
    }
}

struct HistoryTile: View {
    let item: CaptureItem
    let revision: Int
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(BlinkTheme.workspace)
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(4)
                } else {
                    ProgressView().controlSize(.small)
                }
                if item.kind == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
            }
            .frame(height: 130)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(BlinkTheme.accent.opacity(hovering ? 0.8 : 0), lineWidth: 2))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.fileURL.lastPathComponent).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(item.date.formatted(.relative(presentation: .named))) · \(item.pixelWidth)×\(item.pixelHeight)")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(BlinkTheme.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(BlinkTheme.border) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { open() }
        .onDrag { NSItemProvider(contentsOf: item.fileURL) ?? NSItemProvider() }
        .help("Double-click to \(item.kind == .image ? "annotate" : "play") · drag into any app")
        .contextMenu {
            Button(item.kind == .image ? "Annotate…" : "Play") { open() }
            Button("Copy") { OutputManager.shared.copy(item: item) }
            if item.kind == .image {
                Button("Pin to Screen") { PinManager.shared.pin(item: item) }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.fileURL]) }
            if item.isInternal {
                Button("Save to Folder") { OutputManager.shared.saveToUserFolder(item) }
            }
            Divider()
            Button("Remove from History") { HistoryStore.shared.remove(item) }
            Button("Move to Trash", role: .destructive) { HistoryStore.shared.remove(item, deleteFile: true) }
        }
        .task(id: "\(item.id)-\(revision)") {
            let url = item.fileURL
            let kind = item.kind
            thumbnail = await Task.detached(priority: .utility) {
                kind == .image ? ImageIOHelpers.thumbnail(url: url, maxPixel: 520) : ImageIOHelpers.videoThumbnail(url: url, maxPixel: 520)
            }.value
        }
    }

    private func open() {
        if item.kind == .image {
            EditorWindowController.open(item: item)
        } else {
            NSWorkspace.shared.open(item.fileURL)
        }
    }
}
