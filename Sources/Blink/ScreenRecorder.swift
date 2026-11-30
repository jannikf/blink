import AVFoundation
import Cocoa
import ScreenCaptureKit

/// Records a display (or part of one) to an .mp4 using ScreenCaptureKit's SCRecordingOutput.
@MainActor
final class ScreenRecorder: NSObject, ObservableObject {
    static let shared = ScreenRecorder()

    enum State: Equatable { case idle, starting, recording, finishing }

    @Published private(set) var state: State = .idle
    @Published private(set) var startDate: Date?
    var onStateChange: (() -> Void)?

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var outputURL: URL?
    private var framePanel: NSPanel?

    var isActive: Bool { state != .idle }

    /// Stops and waits (up to ~6 s) for the file to be finalized — used when quitting.
    func stopAndWait(_ done: @escaping () -> Void) {
        stop()
        func poll(_ n: Int) {
            if state == .idle || n == 0 { done(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { poll(n - 1) } }
        }
        poll(30)
    }

    /// - Parameter rect: Cocoa global rect to record, or nil for the whole screen.
    func start(screen: NSScreen, rect: NSRect?) async {
        guard state == .idle else { return }
        setState(.starting)
        do {
            let filter = try await CaptureEngine.shared.recordingFilter(for: screen)
            let config = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            let region = (rect ?? screen.frame).intersection(screen.frame)
            if rect != nil {
                // sourceRect is in display-local points with a top-left origin.
                config.sourceRect = CGRect(x: region.minX - screen.frame.minX,
                                           y: screen.frame.maxY - region.maxY,
                                           width: region.width, height: region.height)
            }
            // H.264/HEVC need even dimensions.
            config.width = Int(region.width * scale) & ~1
            config.height = Int(region.height * scale) & ~1
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.showsCursor = true
            config.showMouseClicks = Settings.recordShowClicks
            config.capturesAudio = Settings.recordSystemAudio
            config.excludesCurrentProcessAudio = true
            if Settings.recordMicrophone {
                config.captureMicrophone = true
            }
            config.queueDepth = 6

            let url = Settings.uniqueOutputURL(prefix: "Recording", fileExtension: "mp4")
            let recConfig = SCRecordingOutputConfiguration()
            recConfig.outputURL = url
            recConfig.outputFileType = .mp4
            recConfig.videoCodecType = .hevc

            let output = SCRecordingOutput(configuration: recConfig, delegate: self)
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addRecordingOutput(output)
            try await stream.startCapture()

            self.stream = stream
            self.recordingOutput = output
            self.outputURL = url
            startDate = Date()
            showFrame(around: rect.map { $0.intersection(screen.frame) })
            setState(.recording)
            Logger.shared.log("Recording started → \(url.lastPathComponent) (\(config.width)×\(config.height))")
        } catch {
            Logger.shared.error("Could not start recording: \(error)")
            teardown()
            if (error as? CaptureError) == .permissionDenied {
                Notifier.showPermissionHelp()
            } else {
                Notifier.showError("Could not start recording: \(error.localizedDescription)")
            }
        }
    }

    func stop() {
        guard state == .recording, let stream else { return }
        setState(.finishing)
        hideFrame()
        Task {
            do {
                try await stream.stopCapture()
            } catch {
                Logger.shared.error("stopCapture failed: \(error)")
                finish(error: error)
                return
            }
            // Success is normally reported through recordingOutputDidFinishRecording; don't hang if it never comes.
            try? await Task.sleep(for: .seconds(5))
            if self.state == .finishing && self.stream === stream {
                Logger.shared.error("No finish callback after stopCapture — finalizing anyway")
                self.finish(error: nil)
            }
        }
    }

    private func finish(error: Error?) {
        guard state != .idle else { return }
        let url = outputURL
        teardown()
        if let error {
            Notifier.showError("Recording failed: \(error.localizedDescription)")
        } else if let url, FileManager.default.fileExists(atPath: url.path) {
            Logger.shared.log("Recording saved: \(url.path)")
            OutputManager.shared.deliverVideo(at: url)
        }
    }

    private func teardown() {
        hideFrame()
        stream = nil
        recordingOutput = nil
        outputURL = nil
        startDate = nil
        setState(.idle)
    }

    private func setState(_ new: State) {
        state = new
        onStateChange?()
    }

    // MARK: Recording frame (excluded from the recording itself)

    private func showFrame(around rect: NSRect?) {
        guard let rect else { return }
        let inset: CGFloat = 4
        let frame = rect.insetBy(dx: -inset, dy: -inset)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let border = CAShapeLayer()
        border.path = CGPath(rect: view.bounds.insetBy(dx: 1.5, dy: 1.5), transform: nil)
        border.fillColor = nil
        border.strokeColor = NSColor.systemRed.cgColor
        border.lineWidth = 2
        border.lineDashPattern = [6, 4]
        view.layer?.addSublayer(border)
        panel.contentView = view
        ChromeWindows.register(panel)
        panel.orderFrontRegardless()
        framePanel = panel
    }

    private func hideFrame() {
        framePanel?.orderOut(nil)
        framePanel = nil
    }
}

extension ScreenRecorder: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            guard stream === self.stream else { return }   // stale callback from an older stream
            Logger.shared.error("Stream stopped with error: \(error)")
            // While finishing, a stop error is expected noise: keep whatever was written.
            self.finish(error: self.state == .finishing ? nil : error)
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            guard recordingOutput === self.recordingOutput else { return }
            self.finish(error: nil)
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            guard recordingOutput === self.recordingOutput else { return }
            Logger.shared.error("Recording output failed: \(error)")
            self.finish(error: error)
        }
    }
}
