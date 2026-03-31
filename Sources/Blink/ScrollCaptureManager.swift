import Cocoa
import ScreenCaptureKit
import UserNotifications

class ScrollCaptureManager {

    private let screenCapture: ScreenCapture
    private let maxFrames = 50
    private let scrollDelayMs: UInt64 = 400_000_000 // 400ms in nanoseconds

    init(screenCapture: ScreenCapture) {
        self.screenCapture = screenCapture
    }

    func captureScrollingWindow(windowID: CGWindowID, windowFrame: CGRect) {
        Task {
            do {
                let image = try await performScrollCapture(windowID: windowID, windowFrame: windowFrame)
                await MainActor.run {
                    self.saveAndCopy(image)
                }
            } catch {
                await MainActor.run {
                    self.showError("Scroll capture failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Core Capture Loop

    private func performScrollCapture(windowID: CGWindowID, windowFrame: CGRect) async throws -> CGImage {
        // Activate the target window
        let content = try await SCShareableContent.current
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw ScreenCapture.ScrollCaptureError.windowNotFound
        }

        if let app = scWindow.owningApplication,
           let runningApp = NSRunningApplication(processIdentifier: app.processID) {
            runningApp.activate()
            try await Task.sleep(nanoseconds: 300_000_000)
        }

        // Send Cmd+Up to scroll to top
        sendKeyEvent(keyCode: 0x7E, flags: .maskCommand) // Up arrow + Cmd
        try await Task.sleep(nanoseconds: 500_000_000)

        // Capture first frame
        var frames: [CGImage] = []
        var overlaps: [Int] = []

        let firstFrame = try await screenCapture.captureWindowCGImage(windowID: windowID)
        frames.append(firstFrame)

        // Capture loop
        for _ in 1..<maxFrames {
            // Scroll down
            sendScrollDown(windowFrame: windowFrame)
            try await Task.sleep(nanoseconds: scrollDelayMs)

            // Capture current frame
            let currentFrame = try await screenCapture.captureWindowCGImage(windowID: windowID)

            // Check if we've reached the bottom (identical frames)
            if framesAreIdentical(frames.last!, currentFrame) {
                break
            }

            // Find overlap between consecutive frames
            let overlap = findOverlap(previous: frames.last!, current: currentFrame)
            overlaps.append(overlap)
            frames.append(currentFrame)
        }

        // Stitch frames together
        if frames.count == 1 {
            return frames[0]
        }

        return try stitchFrames(frames: frames, overlaps: overlaps)
    }

    // MARK: - Scroll & Key Events

    private func sendScrollDown(windowFrame: CGRect) {
        let scrollAmount = Int32(windowFrame.height * 0.7)
        let centerX = windowFrame.midX
        let centerY = windowFrame.midY

        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: -scrollAmount, // negative = scroll down
            wheel2: 0,
            wheel3: 0
        ) else { return }

        event.location = CGPoint(x: centerX, y: centerY)
        event.post(tap: .cghidEventTap)
    }

    private func sendKeyEvent(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            return
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    // MARK: - Frame Comparison

    private func framesAreIdentical(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }

        guard let dataA = a.dataProvider?.data as Data?,
              let dataB = b.dataProvider?.data as Data? else {
            return false
        }

        let bytesPerPixel = a.bitsPerPixel / 8
        let totalPixels = a.width * a.height
        let sampleCount = min(1000, totalPixels)
        let stride = max(1, totalPixels / sampleCount)

        var matchCount = 0
        for i in Swift.stride(from: 0, to: totalPixels, by: stride) {
            let offset = i * bytesPerPixel
            guard offset + bytesPerPixel <= dataA.count,
                  offset + bytesPerPixel <= dataB.count else { continue }

            var match = true
            for c in 0..<min(3, bytesPerPixel) { // Compare RGB channels
                let diff = abs(Int(dataA[offset + c]) - Int(dataB[offset + c]))
                if diff > 3 { // tolerance
                    match = false
                    break
                }
            }
            if match { matchCount += 1 }
        }

        let matchRatio = Double(matchCount) / Double(sampleCount)
        return matchRatio > 0.95
    }

    // MARK: - Overlap Detection

    private func findOverlap(previous: CGImage, current: CGImage) -> Int {
        let height = previous.height
        let width = previous.width

        guard width == current.width, height == current.height else { return 0 }

        guard let prevData = previous.dataProvider?.data as Data?,
              let currData = current.dataProvider?.data as Data? else {
            return 0
        }

        let bytesPerRow = previous.bytesPerRow
        let bytesPerPixel = previous.bitsPerPixel / 8

        // Extract a reference strip from 75% down in the previous frame (10 rows)
        let stripHeight = 10
        let refY = Int(Double(height) * 0.75)

        // Search for this strip in the top 5%-50% of the current frame
        let searchStart = Int(Double(height) * 0.05)
        let searchEnd = Int(Double(height) * 0.50)

        // Sample pixels across the strip for comparison (every 4th pixel for speed)
        let pixelStride = 4

        for matchY in searchStart..<searchEnd {
            var stripMatches = true

            for row in 0..<stripHeight {
                let prevRow = refY + row
                let currRow = matchY + row

                guard prevRow < height, currRow < height else {
                    stripMatches = false
                    break
                }

                var rowMatchCount = 0
                var rowSampleCount = 0

                var x = 0
                while x < width {
                    let prevOffset = prevRow * bytesPerRow + x * bytesPerPixel
                    let currOffset = currRow * bytesPerRow + x * bytesPerPixel

                    guard prevOffset + 2 < prevData.count,
                          currOffset + 2 < currData.count else {
                        x += pixelStride
                        continue
                    }

                    rowSampleCount += 1
                    let diff = abs(Int(prevData[prevOffset]) - Int(currData[currOffset]))
                        + abs(Int(prevData[prevOffset + 1]) - Int(currData[currOffset + 1]))
                        + abs(Int(prevData[prevOffset + 2]) - Int(currData[currOffset + 2]))

                    if diff < 15 {
                        rowMatchCount += 1
                    }

                    x += pixelStride
                }

                if rowSampleCount == 0 || Double(rowMatchCount) / Double(rowSampleCount) < 0.90 {
                    stripMatches = false
                    break
                }
            }

            if stripMatches {
                // overlap = height - refY + matchY
                return height - refY + matchY
            }
        }

        // No overlap found — use a conservative default (20% overlap)
        return Int(Double(height) * 0.2)
    }

    // MARK: - Stitching

    private func stitchFrames(frames: [CGImage], overlaps: [Int]) throws -> CGImage {
        guard let first = frames.first else {
            throw NSError(domain: "ScrollCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "No frames to stitch"])
        }

        let width = first.width

        // Calculate total height
        var totalHeight = first.height
        for overlap in overlaps {
            totalHeight += first.height - overlap
        }

        let colorSpace = first.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = first.bitmapInfo.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: totalHeight,
            bitsPerComponent: first.bitsPerComponent,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw NSError(domain: "ScrollCapture", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
        }

        // Draw frames from top to bottom
        // CGContext has origin at bottom-left, so we draw from top (highest Y) downward
        var yOffset = totalHeight - first.height
        context.draw(first, in: CGRect(x: 0, y: yOffset, width: width, height: first.height))

        for i in 0..<overlaps.count {
            let frame = frames[i + 1]
            let overlap = overlaps[i]
            let visibleHeight = frame.height - overlap

            // Crop the frame to only the non-overlapping bottom portion
            if let cropped = frame.cropping(to: CGRect(x: 0, y: 0, width: frame.width, height: visibleHeight)) {
                yOffset -= visibleHeight
                context.draw(cropped, in: CGRect(x: 0, y: yOffset, width: width, height: visibleHeight))
            }
        }

        guard let result = context.makeImage() else {
            throw NSError(domain: "ScrollCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to create final image"])
        }

        return result
    }

    // MARK: - Save & Notify

    private func saveAndCopy(_ cgImage: CGImage) {
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))

        // Copy to clipboard
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([nsImage])

        // Save to file
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())
        let filename = "ScrollCapture-\(timestamp).png"

        let saveDirectory = screenCapture.getSaveDirectory()
        let fileURL = saveDirectory.appendingPathComponent(filename)

        guard let pngData = screenCapture.pngData(from: cgImage) else {
            showError("Failed to convert image")
            return
        }

        do {
            let didStartAccess = saveDirectory.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess {
                    saveDirectory.stopAccessingSecurityScopedResource()
                }
            }

            try pngData.write(to: fileURL)
            showNotification(filename, at: saveDirectory.lastPathComponent)
        } catch {
            showError("Failed to save: \(error.localizedDescription)")
        }
    }

    private func showNotification(_ filename: String, at folder: String) {
        let content = UNMutableNotificationContent()
        content.title = "Scroll Capture Saved"
        content.body = "\(filename) → \(folder)"
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func showError(_ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Scroll Capture Error"
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}
