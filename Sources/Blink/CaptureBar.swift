import Cocoa
import Combine
import SwiftUI

// MARK: - Glass

/// Set BLINK_LEGACY_GLASS=1 to use the pre-macOS 26 material (also used for off-screen renders,
/// which can't draw Liquid Glass).
let blinkUsesLegacyGlass = ProcessInfo.processInfo.environment["BLINK_LEGACY_GLASS"] != nil

extension View {
    /// Liquid Glass on macOS 26+, a translucent material before that.
    @ViewBuilder
    func blinkGlass(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *), !blinkUsesLegacyGlass {
            self.glassEffect(.regular.tint(BlinkTheme.aubergine.opacity(0.35)), in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
                .background(BlinkTheme.aubergine.opacity(0.35), in: shape)
                .overlay { shape.strokeBorder(Color.white.opacity(0.14)) }
        }
    }
}

// MARK: - Controller

/// The floating capture bar: a row of capture tools near the bottom of the screen (above the
/// Dock), with an optional Recents or Settings panel above it. Opened from the menu-bar icon.
@MainActor
final class CaptureBarModel: ObservableObject {
    enum Panel: Equatable { case none, recents, settings }
    enum RecentsFilter: String, CaseIterable { case all = "All", screenshots = "Screenshots", videos = "Videos" }

    @Published var panel: Panel = .none
    @Published var filter: RecentsFilter = .all
    @Published var delay = 0
    @Published var settingsTab: SettingsTab = .general
}

@MainActor
final class CaptureBarController {
    static let shared = CaptureBarController()

    let model = CaptureBarModel()
    private var window: CaptureBarPanel?
    private var outsideClickMonitor: Any?
    private var panelObserver: AnyCancellable?

    /// 7 tools + 3 utilities at 88 pt, their spacing, 16 pt inner padding per group, the gap
    /// between the groups and the window margin — with a little slack.
    static let width: CGFloat = 1050
    private static let barHeight: CGFloat = 96
    private static let gap: CGFloat = 12
    private static let margin: CGFloat = 14

    var isVisible: Bool { window?.isVisible == true }

    private init() {
        panelObserver = model.$panel.dropFirst().removeDuplicates().sink { [weak self] panel in
            DispatchQueue.main.async { self?.resize(for: panel, animated: true) }
        }
    }

    func toggle() {
        isVisible ? hide() : show()
    }

    func show(panel: CaptureBarModel.Panel? = nil) {
        if let panel { model.panel = panel }
        let window = self.window ?? makeWindow()
        self.window = window
        HistoryStore.shared.refreshMissingFiles()
        resize(for: model.panel, animated: false, reposition: !window.isVisible)
        if !window.isVisible {
            window.alphaValue = 0
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                window.animator().alphaValue = 1
            }
        } else {
            window.makeKeyAndOrderFront(nil)
        }
        startOutsideClickMonitor()
    }

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { model.settingsTab = tab }
        show(panel: .settings)
    }

    func hide() {
        stopOutsideClickMonitor()
        guard let window, window.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            window.animator().alphaValue = 0
        }) {
            MainActor.assumeIsolated {
                window.orderOut(nil)
                window.alphaValue = 1
            }
        }
    }

    /// Hides the bar, then runs a capture once it is off screen.
    func perform(_ action: CaptureAction, delay: Int? = nil) {
        let delay = delay ?? (action == .recording || action == .scrolling ? 0 : model.delay)
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            CaptureCoordinator.shared.perform(action, delay: delay)
        }
    }

    private func makeWindow() -> CaptureBarPanel {
        let window = CaptureBarPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                                     styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onCancel = { [weak self] in self?.hide() }
        let host = NSHostingView(rootView: CaptureBarView(model: model).environment(\.colorScheme, .dark))
        host.sizingOptions = []
        window.contentView = host
        ChromeWindows.register(window)
        return window
    }

    private func height(for panel: CaptureBarModel.Panel) -> CGFloat {
        let top: CGFloat
        switch panel {
        case .none: top = 0
        case .recents: top = 272 + Self.gap
        case .settings: top = 500 + Self.gap
        }
        return Self.margin * 2 + Self.barHeight + top
    }

    /// Keeps the bar's bottom edge in place and grows/shrinks upwards.
    private func resize(for panel: CaptureBarModel.Panel, animated: Bool, reposition: Bool = false) {
        guard let window else { return }
        let height = height(for: panel)
        var frame = window.frame
        if reposition || !window.isVisible {
            let screen = NSScreen.withMouse ?? NSScreen.main
            let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            frame.origin.x = vf.midX - Self.width / 2
            frame.origin.y = vf.minY + 6
        }
        frame.size = NSSize(width: Self.width, height: height)
        if let screen = window.screen ?? NSScreen.withMouse, frame.maxY > screen.visibleFrame.maxY {
            frame.origin.y = max(screen.visibleFrame.minY, screen.visibleFrame.maxY - height)
        }
        if animated && window.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(frame, display: true)
            }
        } else {
            window.setFrame(frame, display: true)
        }
    }

    private func startOutsideClickMonitor() {
        guard outsideClickMonitor == nil else { return }
        // Clicking anywhere outside Blink closes the bar, like a menu.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            MainActor.assumeIsolated { CaptureBarController.shared.hide() }
        }
    }

    private func stopOutsideClickMonitor() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        outsideClickMonitor = nil
    }
}

final class CaptureBarPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

// MARK: - Root view

struct CaptureBarView: View {
    @ObservedObject var model: CaptureBarModel
    @ObservedObject private var history = HistoryStore.shared
    @ObservedObject private var recorder = ScreenRecorder.shared
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @ObservedObject private var timeLapse = TimeLapseManager.shared
    @ObservedObject private var scrollCapture = ScrollCaptureController.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasPermission = Permissions.hasScreenRecording
    @State private var showTimeLapse = false
    @State private var shortcutsVersion = 0

    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            Group {
                switch model.panel {
                case .recents:
                    RecentsPanel(model: model)
                        .frame(height: 272)
                        .transition(panelTransition)
                case .settings:
                    SettingsView(tab: $model.settingsTab)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                        .frame(height: 500)
                        .blinkGlass(cornerRadius: 30)
                        .transition(panelTransition)
                case .none:
                    EmptyView()
                }
            }
            HStack(spacing: 12) {
                toolGroup
                utilityGroup
            }
            .fixedSize()
            .frame(height: 96)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .tint(BlinkTheme.accent)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.88), value: model.panel)
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.didChange)) { _ in shortcutsVersion += 1 }
        .onAppear { hasPermission = Permissions.hasScreenRecording }
    }

    private var panelTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.97, anchor: .bottom))
    }

    // MARK: Groups

    private var toolGroup: some View {
        HStack(spacing: 4) {
            tool(.area, "Area", symbol: "viewfinder", featured: true)
            tool(.window, "Window", symbol: "macwindow")
            tool(.fullScreen, "Full\nScreen", symbol: "display")
            if scrollCapture.isActive {
                BarButton(symbol: "checkmark.circle.fill", title: "Finish", tint: BlinkTheme.mint,
                          help: "Finish the scrolling capture") {
                    ScrollCaptureController.shared.finish(save: true)
                }
            } else {
                tool(.scrolling, "Scrolling", symbol: "scroll")
            }
            tool(.text, "Text", symbol: "text.viewfinder")
            if recorder.state == .recording {
                BarButton(symbol: "stop.circle.fill", title: "Stop", tint: BlinkTheme.coral, help: "Stop recording") {
                    recorder.stop()
                }
            } else {
                tool(.recording, "Record", symbol: "record.circle", tint: BlinkTheme.coral)
            }
            timeLapseButton
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .blinkGlass(cornerRadius: 28)
        .id(shortcutsVersion)
    }

    private var utilityGroup: some View {
        HStack(spacing: 4) {
            BarButton(symbol: "timer", title: model.delay == 0 ? "Off" : "\(model.delay) s", monospaced: true,
                      help: "Self-timer for captures — click to change") {
                let options = [0, 3, 5, 10]
                let next = options[((options.firstIndex(of: model.delay) ?? 0) + 1) % options.count]
                model.delay = next
            }
            BarButton(symbol: "rectangle.stack", title: "Recents", selected: model.panel == .recents,
                      badge: history.items.isEmpty ? nil : history.items.count, help: "Recent captures") {
                model.panel = model.panel == .recents ? .none : .recents
            }
            Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 44).padding(.horizontal, 4)
            BarButton(symbol: "slider.horizontal.3", title: "Settings", selected: model.panel == .settings,
                      badge: hasPermission ? nil : -1, help: hasPermission ? "Settings" : "Screen Recording permission is missing") {
                model.panel = model.panel == .settings ? .none : .settings
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .blinkGlass(cornerRadius: 28)
    }

    private func tool(_ action: CaptureAction, _ title: String, symbol: String, featured: Bool = false, tint: Color? = nil) -> some View {
        let shortcut = ShortcutStore.shared.shortcut(for: action)
        var help = action.title
        if let shortcut { help += "  \(shortcut.displayString)" }
        if hotKeys.failedActions.contains(action) { help += " — shortcut is used by another app" }
        return BarButton(symbol: symbol, title: title, featured: featured, tint: tint, help: help) {
            CaptureBarController.shared.perform(action)
        }
    }

    @ViewBuilder
    private var timeLapseButton: some View {
        switch timeLapse.state {
        case .recording:
            BarButton(symbol: "stop.circle.fill", title: "\(timeLapse.frameCount)\nframes", tint: BlinkTheme.coral,
                      help: "Stop the time-lapse") { timeLapse.stop() }
        case .processing:
            BarButton(symbol: "hourglass", title: "Saving…", help: "Building the time-lapse video") {}
                .disabled(true)
        case .idle:
            BarButton(symbol: "clock.arrow.circlepath", title: "Time-\nLapse", selected: showTimeLapse,
                      help: "Take a frame at a fixed interval") { showTimeLapse.toggle() }
                .popover(isPresented: $showTimeLapse, arrowEdge: .top) {
                    TimeLapsePopover {
                        showTimeLapse = false
                        CaptureBarController.shared.hide()
                        timeLapse.start()
                    }
                }
        }
    }
}

// MARK: - Bar button

private struct BarButton: View {
    let symbol: String
    let title: String
    var featured = false
    var selected = false
    var tint: Color? = nil
    var badge: Int? = nil
    var monospaced = false
    var help = ""
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(featured ? BlinkTheme.aubergine : (tint ?? .primary))
                    .frame(height: 26)
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .font(.system(size: 13, weight: .semibold, design: monospaced ? .monospaced : .default))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .lineSpacing(-1)
                    .foregroundStyle(featured ? BlinkTheme.aubergine : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 88, height: 80)
            .background { background }
            .overlay(alignment: .topTrailing) { badgeView }
            // Brackets stay inside the button's own frame, so nothing overlaps a neighbour or
            // gets clipped by the bar's rounded edge; the tile is inset to make room for them.
            .overlay { if featured { CornerBrackets().stroke(BlinkTheme.mint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).padding(1.5) } }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .scaleEffect(hovering && isEnabled ? 1.03 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.14), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title.replacingOccurrences(of: "\n", with: " "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if featured {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(BlinkTheme.lavender.opacity(hovering ? 0.9 : 1))
                .padding(6)
        } else if selected {
            shape.fill(Color.white.opacity(0.14))
        } else if hovering {
            shape.fill(Color.white.opacity(0.08))
        }
    }

    @ViewBuilder private var badgeView: some View {
        if let badge {
            Group {
                if badge < 0 {
                    Image(systemName: "exclamationmark").font(.system(size: 11, weight: .heavy))
                } else {
                    Text("\(min(badge, 99))").font(.system(size: 11, weight: .bold, design: .rounded))
                }
            }
            .foregroundStyle(BlinkTheme.aubergine)
            .frame(minWidth: 20, minHeight: 20)
            .padding(.horizontal, badge > 9 ? 3 : 0)
            .background(badge < 0 ? Color.orange : BlinkTheme.mint, in: Capsule())
            .offset(x: -6, y: 2)
        }
    }
}

/// Two corner brackets (top-left, bottom-right) — the Blink "selection" motif.
private struct CornerBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let l: CGFloat = 16, r: CGFloat = 10
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + l))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + l, y: rect.minY))
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - l))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - l, y: rect.maxY))
        return p
    }
}

// MARK: - Time-lapse popover

private struct TimeLapsePopover: View {
    let start: () -> Void
    @AppStorage(SettingsKey.timeLapseInterval) private var interval = 5.0
    private static let steps: [Double] = [1, 2, 3, 5, 10, 15, 20, 30, 60, 120, 300, 600]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Time-Lapse").font(.system(size: 15, weight: .bold))
            Text("Takes a frame of the screen at a fixed interval and turns them into a video.")
                .font(.system(size: 12))
                .foregroundStyle(BlinkTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 0) {
                stepButton("minus", enabled: index > 0) { step(-1) }
                Text("Every \(format(interval))")
                    .font(.system(size: 15, weight: .medium, design: .monospaced))
                    .frame(maxWidth: .infinity)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: interval)
                stepButton("plus", enabled: index < Self.steps.count - 1) { step(1) }
            }
            .padding(3)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.12)) }
            Button(action: start) {
                Label("Start Time-Lapse", systemImage: "record.circle").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(18)
        .frame(width: 280)
    }

    private var index: Int { Self.steps.firstIndex { $0 >= interval } ?? Self.steps.count - 1 }
    private func step(_ delta: Int) { interval = Self.steps[min(max(index + delta, 0), Self.steps.count - 1)] }
    private func format(_ s: Double) -> String { s < 60 ? "\(Int(s)) s" : "\(Int(s / 60)) min" }

    private func stepButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }
}

// MARK: - Recents

private struct RecentsPanel: View {
    @ObservedObject var model: CaptureBarModel
    @ObservedObject private var history = HistoryStore.shared
    @Namespace private var tabs

    private var items: [CaptureItem] {
        switch model.filter {
        case .all: return history.items
        case .screenshots: return history.items.filter { $0.kind == .image }
        case .videos: return history.items.filter { $0.kind == .video }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 18) {
                Text("Recents")
                    .padding(.leading, 6)
                    .font(.system(size: 22, weight: .bold))
                    .tracking(-0.4)
                HStack(spacing: 2) {
                    ForEach(CaptureBarModel.RecentsFilter.allCases, id: \.self) { filter in
                        let selected = model.filter == filter
                        Button {
                            withAnimation(.snappy(duration: 0.22)) { model.filter = filter }
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(selected ? BlinkTheme.aubergine : Color.primary.opacity(0.75))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(BlinkTheme.mint)
                                            .matchedGeometryEffect(id: "filter", in: tabs)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(Color.white.opacity(0.1)) }
                Spacer()
                Button {
                    NSWorkspace.shared.open(Settings.saveDirectory)
                    CaptureBarController.shared.hide()
                } label: {
                    Label("Open Folder", systemImage: "folder").font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.primary.opacity(0.85))
            }

            if items.isEmpty {
                Text(history.items.isEmpty ? "No captures yet — your screenshots and recordings will show up here." : "Nothing here yet.")
                    .font(.system(size: 14))
                    .foregroundStyle(BlinkTheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(items.prefix(40)) { item in
                            CaptureThumbnail(item: item, revision: history.revision)
                                .frame(width: 112 * aspect(of: item), height: 112 + 44)
                        }
                    }
                    // Room for the hover outline and the slight hover zoom, which the scroll
                    // view would otherwise clip.
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .blinkGlass(cornerRadius: 30)
    }

    private func aspect(of item: CaptureItem) -> CGFloat {
        guard item.pixelWidth > 0, item.pixelHeight > 0 else { return 1.5 }
        return min(max(CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight), 0.6), 2.2)
    }
}
