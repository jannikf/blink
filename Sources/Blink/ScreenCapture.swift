import Cocoa
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers
import UserNotifications

class ScreenCapture {

    init() {
        requestNotificationPermission()
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func captureFullScreen() {
        Task {
            do {
                let content = try await SCShareableContent.current
                guard let display = content.displays.first else {
                    showError("No display found")
                    return
                }

                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = display.width * 2
                config.height = display.height * 2
                config.showsCursor = false

                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                await MainActor.run {
                    saveAndCopy(image)
                }
            } catch {
                await MainActor.run {
                    showError("Capture failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func captureArea(_ rect: CGRect) {
        Task {
            do {
                let content = try await SCShareableContent.current
                guard let display = content.displays.first else {
                    showError("No display found")
                    return
                }

                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.sourceRect = rect
                config.width = Int(rect.width) * 2
                config.height = Int(rect.height) * 2
                config.showsCursor = false

                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                await MainActor.run {
                    saveAndCopy(image)
                }
            } catch {
                await MainActor.run {
                    showError("Capture failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func captureWindow(_ windowInfo: [String: Any]) {
        guard let windowID = windowInfo[kCGWindowNumber as String] as? CGWindowID else {
            showError("Invalid window")
            return
        }

        Task {
            do {
                let content = try await SCShareableContent.current

                guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
                    await MainActor.run {
                        showError("Window not found")
                    }
                    return
                }

                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.width = Int(window.frame.width) * 2
                config.height = Int(window.frame.height) * 2
                config.showsCursor = false
                config.captureResolution = .best

                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                await MainActor.run {
                    saveAndCopy(image)
                }
            } catch {
                await MainActor.run {
                    showError("Capture failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func pngData(from cgImage: CGImage) -> Data? {
        return compressedPNG(from: cgImage)
    }

    private func compressedPNG(from cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImagePropertyPNGCompressionFilter: 5  // Paeth filter — best compression for photos
        ]
        CGImageDestinationAddImage(dest, cgImage, [kCGImagePropertyPNGDictionary: options] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    enum ScrollCaptureError: Error {
        case windowNotFound
    }

    func captureWindowCGImage(windowID: CGWindowID) async throws -> CGImage {
        let content = try await SCShareableContent.current

        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw ScrollCaptureError.windowNotFound
        }

        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(window.frame.width) * 2
        config.height = Int(window.frame.height) * 2
        config.showsCursor = false
        config.captureResolution = .best

        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    func captureFullScreenFrame() async -> Data? {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else { return nil }

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = display.width
            config.height = display.height
            config.showsCursor = false

            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return pngData(from: image)
        } catch {
            return nil
        }
    }

    func captureFullScreenCGImage() async -> CGImage? {
        do {
            let content = try await SCShareableContent.current
            guard let display = content.displays.first else { return nil }

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = display.width
            config.height = display.height
            config.showsCursor = false

            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            return nil
        }
    }

    private func saveAndCopy(_ cgImage: CGImage) {
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))

        // Copy to clipboard
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([nsImage])

        // Get save location
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        let timestamp = dateFormatter.string(from: Date())
        let filename = "Screenshot-\(timestamp).png"

        let saveDirectory = getSaveDirectory()
        let fileURL = saveDirectory.appendingPathComponent(filename)

        guard let pngData = compressedPNG(from: cgImage) else {
            showError("Failed to convert image")
            return
        }

        do {
            // Start accessing security-scoped resource if needed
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

    func getSaveDirectory() -> URL {
        // Check for custom save location
        if let bookmark = UserDefaults.standard.data(forKey: "saveLocationBookmark") {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) {
                if isStale {
                    // Try to update the bookmark
                    if let newBookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        UserDefaults.standard.set(newBookmark, forKey: "saveLocationBookmark")
                    }
                }
                return url
            }
        }

        // Default to Desktop
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
    }

    private func showNotification(_ filename: String, at folder: String) {
        let content = UNMutableNotificationContent()
        content.title = "Screenshot Saved"
        content.body = "\(filename) → \(folder)"
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func showError(_ message: String) {
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Screenshot Error"
            alert.informativeText = message
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
}
