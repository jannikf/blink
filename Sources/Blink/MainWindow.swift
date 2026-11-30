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

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    static let shared = MainWindowController()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 640),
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

    func windowWillClose(_ notification: Notification) { AppActivation.windowDidClose() }
}

// MARK: - Main view

struct MainView: View {
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var recorder = ScreenRecorder.shared
    @ObservedObject private var timeLapse = TimeLapseManager.shared
    @State private var delay = 0
    @State private var hasPermission = Permissions.hasScreenRecording
    @State private var shortcutsVersion = 0

    private let columns = [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 14)]

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !hasPermission { permissionBanner }
                    if recorder.state == .recording { recordingBanner }
                    captureSection
                    recentSection
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
        }
        .frame(minWidth: 640, minHeight: 480)
        .background(Color(nsColor: .windowBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasPermission = Permissions.hasScreenRecording
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.didChange)) { _ in shortcutsVersion += 1 }
        .onReceive(Timer.publish(every: 3, on: .main, in: .common).autoconnect()) { _ in
            if !hasPermission { hasPermission = Permissions.hasScreenRecording }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Blink").font(.system(size: 20, weight: .bold))
                Text("Screenshots, annotations, recordings").font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                NSWorkspace.shared.open(Settings.saveDirectory)
            } label: {
                Label("Open Folder", systemImage: "folder")
            }
            Button {
                SettingsWindowController.shared.show()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 34)
        .padding(.bottom, 16)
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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Capture").font(.title3.weight(.semibold))
                Spacer()
                Text("Timer").foregroundStyle(.secondary)
                Picker("Timer", selection: $delay) {
                    Text("Off").tag(0)
                    Text("3 s").tag(3)
                    Text("5 s").tag(5)
                    Text("10 s").tag(10)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                ForEach(CaptureAction.allCases) { action in
                    CaptureTile(
                        title: action == .recording && recorder.state == .recording ? "Stop" : action.shortTitle,
                        symbol: action == .recording && recorder.state == .recording ? "stop.circle.fill" : action.symbolName,
                        shortcut: ShortcutStore.shared.shortcut(for: action)?.displayString,
                        warning: hotKeys.failedActions.contains(action),
                        tint: action == .recording ? .red : .accentColor
                    ) {
                        CaptureCoordinator.shared.perform(action, delay: action == .recording ? 0 : delay)
                    }
                    .id("\(action.rawValue)-\(shortcutsVersion)")
                }
                CaptureTile(
                    title: timeLapse.state == .recording ? "Stop Time-Lapse" : (timeLapse.state == .processing ? "Saving…" : "Time-Lapse"),
                    symbol: "timelapse",
                    shortcut: timeLapse.state == .recording ? "\(timeLapse.frameCount) frames" : "every \(formatInterval(Settings.timeLapseInterval))",
                    warning: false,
                    tint: timeLapse.state == .recording ? .red : .accentColor
                ) {
                    switch timeLapse.state {
                    case .idle: timeLapse.start()
                    case .recording: timeLapse.stop()
                    case .processing: break
                    }
                }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent").font(.title3.weight(.semibold))
                Text("\(history.items.count)").foregroundStyle(.secondary)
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
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 36)).foregroundStyle(.tertiary)
                    Text("No captures yet").font(.headline)
                    Text("Use a shortcut above or the menu bar icon to take your first screenshot.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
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

struct CaptureTile: View {
    let title: String
    let symbol: String
    let shortcut: String?
    let warning: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(height: 30)
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                HStack(spacing: 3) {
                    if warning {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Text(shortcut ?? "No shortcut")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .help(warning ? "This shortcut is in use by macOS or another app. Change it in Settings → Shortcuts." : "")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(hovering ? 1 : 0.7))
            )
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(hovering ? 0.18 : 0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .underPageBackgroundColor))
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
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor.opacity(hovering ? 0.8 : 0), lineWidth: 2))
            VStack(alignment: .leading, spacing: 1) {
                Text(item.fileURL.lastPathComponent).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(item.date.formatted(.relative(presentation: .named))) · \(item.pixelWidth)×\(item.pixelHeight)")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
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
