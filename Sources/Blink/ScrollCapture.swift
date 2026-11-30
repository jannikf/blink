import Cocoa
import ScreenCaptureKit
import SwiftUI

/// Scrolling capture: streams frames from a viewport the user selected while they scroll it by
/// hand, stitches them with `ScrollStitcher`, and shows a live preview next to the viewport.
@MainActor
final class ScrollCaptureController: ObservableObject {
    static let shared = ScrollCaptureController()

    enum Status: Equatable { case starting, waiting, capturing, paused, limitReached, finishing }

    @Published private(set) var isActive = false
    @Published private(set) var status: Status = .starting
    @Published private(set) var preview: NSImage?
    @Published private(set) var pixelSize = CGSize.zero

    /// Called once the session has fully ended (saved or cancelled).
    var onEnd: (() -> Void)?

    private var stream: SCStream?
    private var receiver: ScrollFrameReceiver?
    private var framePanel: NSPanel?
    private var hudPanel: NSPanel?
    private var scale: CGFloat = 2

    /// - Parameter rect: Cocoa global rect of the viewport.
    func start(screen: NSScreen, rect: NSRect) async {
        guard !isActive else { return }
        scale = screen.backingScaleFactor
        // Snap to whole device pixels, so ScreenCaptureKit copies pixels 1:1 instead of resampling.
        let s = scale
        let clipped = rect.intersection(screen.frame)
        let region = NSRect(x: (clipped.minX * s).rounded() / s, y: (clipped.minY * s).rounded() / s,
                            width: (clipped.width * s).rounded(.down) / s, height: (clipped.height * s).rounded(.down) / s)
        guard region.width >= 60, region.height >= 60 else {
            Notifier.showToast("Select a larger area to scroll", symbol: "exclamationmark.triangle.fill")
            end()
            return
        }
        isActive = true
        status = .starting
        preview = nil
        pixelSize = .zero

        // Show the frame and the panel first: the filter below excludes Blink's on-screen windows,
        // and they must exist by then. (A panel that leaked into the frames would be a large
        // non-scrolling block in the middle of the content and break the matching.)
        showFrame(around: region)
        showHUD(next: region, on: screen)
        do {
            let filter = try await CaptureEngine.shared.recordingFilter(for: screen)
            let config = SCStreamConfiguration()
            config.sourceRect = CGRect(x: region.minX - screen.frame.minX,
                                       y: screen.frame.maxY - region.maxY,
                                       width: region.width, height: region.height)
            config.width = Int((region.width * scale).rounded())
            config.height = Int((region.height * scale).rounded())
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = CGColorSpace.sRGB
            config.showsCursor = false
            config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            config.queueDepth = 4

            let receiver = ScrollFrameReceiver { update in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { ScrollCaptureController.shared.apply(update) }
                }
            }
            let stream = SCStream(filter: filter, configuration: config, delegate: receiver)
            try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: receiver.queue)
            try await stream.startCapture()
            self.stream = stream
            self.receiver = receiver
            status = .waiting
            Logger.shared.log("Scrolling capture started: \(config.width)×\(config.height) px")
        } catch {
            Logger.shared.error("Could not start scrolling capture: \(error)")
            if (error as? CaptureError) == .permissionDenied {
                Notifier.showPermissionHelp()
            } else {
                Notifier.showError("Could not start scrolling capture: \(error.localizedDescription)")
            }
            end()
        }
    }

    /// Stops streaming; saves the stitched image when `save` is true.
    func finish(save: Bool) {
        guard isActive, status != .finishing else { return }
        status = .finishing
        hidePanels()
        let stream = stream
        let receiver = receiver
        self.stream = nil
        self.receiver = nil
        let scale = scale

        Task {
            try? await stream?.stopCapture()
            guard let receiver else { self.end(); return }
            let image = await receiver.finish(makeImage: save)
            if save, let image {
                Logger.shared.log("Scrolling capture: \(image.width)×\(image.height) px")
                OutputManager.shared.deliver(image: image, scale: scale)
            } else if save {
                Notifier.showToast("Nothing was captured", symbol: "exclamationmark.triangle.fill")
            }
            self.end()
        }
    }

    private func end() {
        hidePanels()
        stream = nil
        receiver = nil
        isActive = false
        preview = nil
        let callback = onEnd
        onEnd = nil
        callback?()
    }

    private func apply(_ update: ScrollFrameReceiver.Update) {
        guard isActive, status != .finishing else { return }
        if let error = update.error {
            Logger.shared.error("Scrolling capture stream stopped: \(error)")
            finish(save: true)
            return
        }
        if let image = update.preview {
            preview = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        }
        pixelSize = update.size
        switch update.outcome {
        case .waiting?: if status == .starting { status = .waiting }
        case .unchanged?: if status == .paused { status = .capturing }
        case .moved?: status = .capturing
        case .uncertain?: if status != .limitReached { status = .paused }
        case .limitReached?: status = .limitReached
        case nil: break
        }
    }

    // MARK: Panels

    private func showFrame(around rect: NSRect) {
        let inset: CGFloat = 5
        let frame = rect.insetBy(dx: -inset, dy: -inset)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true      // scrolling must reach the app underneath
        panel.level = .statusBar
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let border = CAShapeLayer()
        border.path = CGPath(roundedRect: view.bounds.insetBy(dx: 2, dy: 2), cornerWidth: 6, cornerHeight: 6, transform: nil)
        border.fillColor = nil
        border.strokeColor = BlinkLogo.lavender.cgColor
        border.lineWidth = 3
        border.lineDashPattern = [10, 6]
        view.layer?.addSublayer(border)
        panel.contentView = view
        ChromeWindows.register(panel)
        panel.orderFrontRegardless()
        framePanel = panel
    }

    private func showHUD(next rect: NSRect, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let gap: CGFloat = 18
        // Prefer a spot outside the captured area: right, left, below, above. Only if none fits,
        // overlap the area (the panel is still excluded from the capture).
        var size = NSSize(width: 290, height: min(500, visible.height - 16))
        let topY = min(rect.maxY, visible.maxY) - size.height
        var origin: NSPoint
        if rect.maxX + gap + size.width <= visible.maxX {
            origin = NSPoint(x: rect.maxX + gap, y: topY)
        } else if rect.minX - gap - size.width >= visible.minX {
            origin = NSPoint(x: rect.minX - gap - size.width, y: topY)
        } else if rect.minY - gap - 260 >= visible.minY {
            size.height = min(size.height, rect.minY - gap - visible.minY)
            origin = NSPoint(x: min(rect.maxX, visible.maxX) - size.width, y: rect.minY - gap - size.height)
        } else if rect.maxY + gap + 260 <= visible.maxY {
            size.height = min(size.height, visible.maxY - rect.maxY - gap)
            origin = NSPoint(x: min(rect.maxX, visible.maxX) - size.width, y: rect.maxY + gap)
        } else {
            origin = NSPoint(x: min(rect.maxX, visible.maxX) - size.width - 12, y: topY)
        }
        let x = origin.x
        let y = max(visible.minY + 8, origin.y)

        let panel = HUDPanel(contentRect: NSRect(origin: NSPoint(x: x, y: y), size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ScrollCaptureHUD(controller: self))
        ChromeWindows.register(panel)
        panel.orderFrontRegardless()
        hudPanel = panel
    }

    private func hidePanels() {
        framePanel?.orderOut(nil)
        hudPanel?.orderOut(nil)
        framePanel = nil
        hudPanel = nil
    }
}

private final class HUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

// MARK: - Frame receiver

/// Receives frames on its own queue and feeds them to the stitcher. All stitcher access happens
/// on `queue`.
final class ScrollFrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Update {
        var outcome: ScrollStitcher.Outcome?
        var preview: CGImage?
        var size: CGSize = .zero
        var error: String?
    }

    let queue = DispatchQueue(label: "app.blink.scroll-capture", qos: .userInitiated)
    private let onUpdate: (Update) -> Void
    private var stitcher: ScrollStitcher?
    private var lastPreview = Date.distantPast
    private var stopped = false
    private var counts: [String: Int] = [:]
    private var consecutiveUncertain = 0
    private var processingTime: TimeInterval = 0
    /// Hidden diagnostic: `defaults write com.blink.app scrollCaptureSaveFrames -bool YES` keeps
    /// up to 300 raw frames in ~/Library/Caches/com.blink.app/ScrollFrames for analysis.
    private let frameDumpDirectory: URL? = {
        guard UserDefaults.standard.bool(forKey: "scrollCaptureSaveFrames"),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = caches.appendingPathComponent("com.blink.app/ScrollFrames/\(formatter.string(from: Date()))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var dumpedFrames = 0

    init(onUpdate: @escaping (Update) -> Void) {
        self.onUpdate = onUpdate
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !stopped, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let frame = BGRAFrame(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer),
                              bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer), base: UnsafeRawPointer(base))

        dumpIfEnabled(frame)
        let start = Date()
        let outcome: ScrollStitcher.Outcome
        if let stitcher {
            outcome = stitcher.process(frame)
        } else {
            stitcher = ScrollStitcher(firstFrame: frame, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            outcome = .waiting
            Logger.shared.log("Scrolling capture: first frame \(frame.width)×\(frame.height) px")
        }
        guard let stitcher else { return }
        processingTime += Date().timeIntervalSince(start)
        record(outcome, stitcher)

        // The preview is cheap but not free: refresh it at most ~8 times a second.
        var preview: CGImage?
        let now = Date()
        if now.timeIntervalSince(lastPreview) > 0.12 {
            lastPreview = now
            preview = stitcher.makePreview(width: 520, tailAspect: 1.25)
        }
        onUpdate(Update(outcome: outcome, preview: preview,
                        size: CGSize(width: stitcher.width, height: stitcher.outputHeight)))
    }

    private func record(_ outcome: ScrollStitcher.Outcome, _ stitcher: ScrollStitcher) {
        let key: String
        switch outcome {
        case .waiting: key = "waiting"
        case .unchanged: key = "unchanged"
        case .moved: key = "moved"
        case .uncertain: key = "uncertain"
        case .limitReached: key = "limit"
        }
        counts[key, default: 0] += 1
        if outcome == .uncertain {
            consecutiveUncertain += 1
            // Log the first rejection of a pause and then every 30th, with the reason.
            if consecutiveUncertain == 1 || consecutiveUncertain % 30 == 0 {
                Logger.shared.log("Scrolling capture paused (\(consecutiveUncertain)): \(stitcher.lastRejection)")
            }
        } else {
            if consecutiveUncertain > 0 { Logger.shared.log("Scrolling capture resumed after \(consecutiveUncertain) frames") }
            consecutiveUncertain = 0
        }
    }

    private func dumpIfEnabled(_ frame: BGRAFrame) {
        guard let dir = frameDumpDirectory, dumpedFrames < 300 else { return }
        dumpedFrames += 1
        var data = Data(capacity: frame.width * frame.height * 4)
        for y in 0..<frame.height { data.append(Data(bytes: frame.row(y), count: frame.width * 4)) }
        let url = dir.appendingPathComponent(String(format: "%04d.png", dumpedFrames))
        let (w, h) = (frame.width, frame.height)
        DispatchQueue.global(qos: .utility).async {
            guard let provider = CGDataProvider(data: data as CFData),
                  let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
                  let png = ImageIOHelpers.pngData(image, scale: 1) else { return }
            try? png.write(to: url)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onUpdate(Update(error: error.localizedDescription))
    }

    /// Stops processing and returns the stitched image (built on the receiver's queue).
    func finish(makeImage: Bool) async -> CGImage? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.stopped = true
                let frames = self.counts.values.reduce(0, +)
                let summary = self.counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                Logger.shared.log(String(format: "Scrolling capture ended: %d frames (%@), %.1f ms/frame, header %d px, footer %d px, %@",
                                         frames, summary, frames > 0 ? self.processingTime * 1000 / Double(frames) : 0,
                                         self.stitcher?.headerHeight ?? 0, self.stitcher?.footerHeight ?? 0,
                                         makeImage ? "saved" : "cancelled"))
                let image = makeImage ? self.stitcher?.makeImage() : nil
                self.stitcher = nil
                continuation.resume(returning: image)
            }
        }
    }
}

// MARK: - HUD

struct ScrollCaptureHUD: View {
    @ObservedObject var controller: ScrollCaptureController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "scroll")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(BlinkTheme.accent)
                Text("Scrolling Capture")
                    .font(.system(size: 15, weight: .bold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusTitle).font(.system(size: 13, weight: .semibold))
                }
                Text(statusHint)
                    .font(.system(size: 12))
                    .foregroundStyle(BlinkTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .animation(.easeOut(duration: 0.15), value: controller.status)

            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BlinkTheme.workspace)
                if let preview = controller.preview {
                    Image(nsImage: preview)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(6)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 22, weight: .medium))
                        Text("Scroll inside the frame")
                            .font(.system(size: 12))
                    }
                    .foregroundStyle(BlinkTheme.secondaryText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BlinkTheme.border)
            }
            .frame(maxHeight: .infinity)

            Text(verbatim: controller.pixelSize == .zero ? " " : "\(Int(controller.pixelSize.width)) × \(Int(controller.pixelSize.height)) px")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(BlinkTheme.secondaryText)
                .contentTransition(.numericText())

            HStack {
                Button("Cancel") { controller.finish(save: false) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Done") { controller.finish(save: true) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.status == .starting || controller.status == .finishing)
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BlinkTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(BlinkTheme.border)
        }
        .tint(BlinkTheme.accent)
    }

    private var statusTitle: String {
        switch controller.status {
        case .starting: return "Starting…"
        case .waiting: return "Ready"
        case .capturing: return "Capturing"
        case .paused: return "Paused"
        case .limitReached: return "Size limit reached"
        case .finishing: return "Saving…"
        }
    }

    private var statusHint: String {
        switch controller.status {
        case .starting: return "Preparing the capture."
        case .waiting: return "Scroll down slowly inside the frame. Blink adds new content as it appears."
        case .capturing: return "Keep scrolling. Click Done (or press the shortcut again) when you're finished."
        case .paused: return "Lost track of the page — scroll back up a little until capturing resumes."
        case .limitReached: return "The image is as tall as Blink allows. Click Done to save it."
        case .finishing: return "Building the image."
        }
    }

    private var statusColor: Color {
        switch controller.status {
        case .capturing: return BlinkTheme.mint
        case .paused: return .orange
        case .limitReached: return BlinkTheme.coral
        default: return BlinkTheme.secondaryText
        }
    }
}
