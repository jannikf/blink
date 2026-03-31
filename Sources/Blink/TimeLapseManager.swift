import AVFoundation
import Cocoa
import CoreVideo
import UserNotifications

class TimeLapseManager {

    enum State {
        case idle
        case recording
        case processing
    }

    private(set) var state: State = .idle {
        didSet { onStateChange?() }
    }

    var interval: TimeInterval {
        get {
            let stored = UserDefaults.standard.double(forKey: "timeLapseInterval")
            return stored > 0 ? stored : 5.0
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "timeLapseInterval")
        }
    }

    var onStateChange: (() -> Void)?

    private var timer: Timer?
    private var frameCount: Int = 0
    private let screenCapture: ScreenCapture

    // AVFoundation
    private var assetWriter: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var outputURL: URL?
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0

    // Security-scoped access
    private var didStartSecurityAccess = false
    private var securityScopedURL: URL?

    init(screenCapture: ScreenCapture) {
        self.screenCapture = screenCapture
    }

    // MARK: - Controls

    func start() {
        guard state == .idle else { return }

        frameCount = 0
        assetWriter = nil
        writerInput = nil
        pixelBufferAdaptor = nil
        outputURL = nil
        videoWidth = 0
        videoHeight = 0

        state = .recording

        captureFrame()

        let currentInterval = interval
        timer = Timer.scheduledTimer(withTimeInterval: currentInterval, repeats: true) { [weak self] _ in
            self?.captureFrame()
        }
    }

    func stop() {
        guard state == .recording else { return }
        timer?.invalidate()
        timer = nil

        if frameCount == 0 {
            showAlert("No frames were captured.")
            cleanup()
            state = .idle
            return
        }

        state = .processing
        finishWriting()
    }

    func cancel() {
        timer?.invalidate()
        timer = nil

        if let writer = assetWriter, writer.status == .writing {
            writer.cancelWriting()
        }

        // Delete the partial file
        if let url = outputURL {
            try? FileManager.default.removeItem(at: url)
        }

        cleanup()
        state = .idle
    }

    // MARK: - Frame Capture

    private func captureFrame() {
        Task {
            guard let cgImage = await screenCapture.captureFullScreenCGImage() else { return }

            await MainActor.run {
                guard state == .recording else { return }

                let width = cgImage.width
                let height = cgImage.height

                // Lazily set up the writer on the first frame
                if assetWriter == nil {
                    guard setupAssetWriter(width: width, height: height) else { return }
                }

                guard let adaptor = pixelBufferAdaptor,
                      let input = writerInput,
                      input.isReadyForMoreMediaData else { return }

                guard let pixelBuffer = createPixelBuffer(from: cgImage) else { return }

                let presentationTime = CMTime(value: Int64(frameCount), timescale: 10) // 10 fps
                adaptor.append(pixelBuffer, withPresentationTime: presentationTime)

                frameCount += 1
            }
        }
    }

    // MARK: - AVAssetWriter Setup

    private func setupAssetWriter(width: Int, height: Int) -> Bool {
        // Ensure even dimensions (required by H.264)
        videoWidth = width % 2 == 0 ? width : width + 1
        videoHeight = height % 2 == 0 ? height : height + 1

        let saveDir = screenCapture.getSaveDirectory()
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())
        let filename = "Timelapse-\(timestamp).mp4"

        // Start security-scoped access
        securityScopedURL = saveDir
        didStartSecurityAccess = saveDir.startAccessingSecurityScopedResource()

        let url = saveDir.appendingPathComponent(filename)
        outputURL = url

        do {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

            let videoSettings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: videoWidth,
                AVVideoHeightKey: videoHeight,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: videoWidth * videoHeight * 4,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ]
            ]

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
            input.expectsMediaDataInRealTime = true

            let sourcePixelBufferAttributes: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: videoWidth,
                kCVPixelBufferHeightKey as String: videoHeight,
            ]

            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: sourcePixelBufferAttributes
            )

            writer.add(input)
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)

            assetWriter = writer
            writerInput = input
            pixelBufferAdaptor = adaptor

            return true
        } catch {
            showAlert("Failed to create video writer: \(error.localizedDescription)")
            cleanup()
            return false
        }
    }

    // MARK: - Pixel Buffer Conversion

    private func createPixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            videoWidth,
            videoHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: videoWidth,
            height: videoHeight,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: videoWidth, height: videoHeight))
        return buffer
    }

    // MARK: - Finish Writing

    private func finishWriting() {
        guard let writer = assetWriter, let input = writerInput else {
            cleanup()
            state = .idle
            return
        }

        input.markAsFinished()

        writer.finishWriting { [weak self] in
            DispatchQueue.main.async {
                guard let self = self else { return }

                if writer.status == .completed, let url = self.outputURL {
                    self.showNotification(url.lastPathComponent,
                                          at: url.deletingLastPathComponent().lastPathComponent)
                } else if let error = writer.error {
                    self.showAlert("Failed to save video: \(error.localizedDescription)")
                }

                self.cleanup()
                self.state = .idle
            }
        }
    }

    // MARK: - Helpers

    private func cleanup() {
        assetWriter = nil
        writerInput = nil
        pixelBufferAdaptor = nil
        outputURL = nil
        frameCount = 0
        videoWidth = 0
        videoHeight = 0

        if didStartSecurityAccess {
            securityScopedURL?.stopAccessingSecurityScopedResource()
        }
        didStartSecurityAccess = false
        securityScopedURL = nil
    }

    private func showNotification(_ filename: String, at folder: String) {
        let content = UNMutableNotificationContent()
        content.title = "Time-Lapse Saved"
        content.body = "\(filename) → \(folder)"
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func showAlert(_ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Time-Lapse Error"
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}
