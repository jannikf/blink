import AVFoundation
import Cocoa
import CoreVideo

/// Periodic screenshots of one display, assembled into a 10 fps HEVC video.
@MainActor
final class TimeLapseManager: ObservableObject {
    static let shared = TimeLapseManager()

    enum State { case idle, recording, processing }

    @Published private(set) var state: State = .idle { didSet { onStateChange?() } }
    @Published private(set) var frameCount = 0
    var onStateChange: (() -> Void)?

    private var timer: Timer?
    private var screen: NSScreen?
    private var captureInFlight = false
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var videoSize = CGSize.zero

    private let fps: Int32 = 10
    private let maxWidth: CGFloat = 3840

    func start() {
        guard state == .idle else { return }
        guard Permissions.hasScreenRecording else { Notifier.showPermissionHelp(); return }
        screen = NSScreen.withMouse
        frameCount = 0
        state = .recording
        Logger.shared.log("Time-lapse started (every \(Settings.timeLapseInterval)s)")
        captureFrame()
        let t = Timer(timeInterval: Settings.timeLapseInterval, repeats: true) { _ in
            MainActor.assumeIsolated { TimeLapseManager.shared.captureFrame() }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        guard state == .recording else { return }
        timer?.invalidate()
        timer = nil
        guard frameCount > 0, let writer, let input else {
            reset(deleteOutput: true)
            Notifier.showError("No time-lapse frames were captured.")
            return
        }
        state = .processing
        input.markAsFinished()
        let url = outputURL
        writer.finishWriting {
            Task { @MainActor in
                let manager = TimeLapseManager.shared
                if writer.status == .completed, let url {
                    Logger.shared.log("Time-lapse saved: \(url.path) (\(manager.frameCount) frames)")
                    manager.reset(deleteOutput: false)
                    OutputManager.shared.deliverVideo(at: url)
                } else {
                    Notifier.showError("Could not save the time-lapse: \(writer.error?.localizedDescription ?? "unknown error")")
                    manager.reset(deleteOutput: true)
                }
            }
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        if writer?.status == .writing { writer?.cancelWriting() }
        reset(deleteOutput: true)
    }

    private func reset(deleteOutput: Bool) {
        if deleteOutput, let outputURL { try? FileManager.default.removeItem(at: outputURL) }
        writer = nil
        input = nil
        adaptor = nil
        outputURL = nil
        screen = nil
        captureInFlight = false
        frameCount = 0
        state = .idle
    }

    private func captureFrame() {
        guard state == .recording, !captureInFlight else { return }
        guard let screen = screen.flatMap({ s in NSScreen.screens.first { $0.displayID == s.displayID } }) ?? NSScreen.main else { return }
        captureInFlight = true
        Task {
            defer { captureInFlight = false }
            do {
                let image = try await CaptureEngine.shared.captureScreen(screen)
                guard state == .recording else { return }
                append(image)
            } catch {
                Logger.shared.error("Time-lapse frame failed: \(error)")
            }
        }
    }

    private func append(_ image: CGImage) {
        if writer == nil && !setupWriter(for: image) {
            cancel()
            return
        }
        guard let input, let adaptor, input.isReadyForMoreMediaData else {
            Logger.shared.log("Time-lapse writer busy — frame skipped")
            return
        }
        guard let buffer = makePixelBuffer(from: image, pool: adaptor.pixelBufferPool) else { return }
        if adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frameCount), timescale: fps)) {
            frameCount += 1
        } else {
            Logger.shared.error("Time-lapse append failed: \(writer?.error?.localizedDescription ?? "?")")
        }
    }

    private func setupWriter(for image: CGImage) -> Bool {
        var w = CGFloat(image.width), h = CGFloat(image.height)
        if w > maxWidth { h = h * maxWidth / w; w = maxWidth }
        videoSize = CGSize(width: Int(w) & ~1, height: Int(h) & ~1)

        let url = Settings.uniqueOutputURL(prefix: "Timelapse", fileExtension: "mp4")
        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoWidthKey: videoSize.width,
                AVVideoHeightKey: videoSize.height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(videoSize.width * videoSize.height)],
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: videoSize.width,
                kCVPixelBufferHeightKey as String: videoSize.height,
            ])
            guard writer.canAdd(input) else { throw CaptureError.cropFailed }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? CaptureError.cropFailed }
            writer.startSession(atSourceTime: .zero)
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.outputURL = url
            return true
        } catch {
            Notifier.showError("Could not create the time-lapse video: \(error.localizedDescription)")
            return false
        }
    }

    private func makePixelBuffer(from image: CGImage, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        if let pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        } else {
            CVPixelBufferCreate(nil, Int(videoSize.width), Int(videoSize.height), kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &buffer)
        }
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                  width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: CGSize(width: ctx.width, height: ctx.height)))
        return buffer
    }
}
