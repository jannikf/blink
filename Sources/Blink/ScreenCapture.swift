import Cocoa
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case windowNotFound
    case cropFailed

    var errorDescription: String? {
        switch self {
        case .permissionDenied: return "Blink does not have Screen Recording permission."
        case .displayNotFound: return "The display could not be found."
        case .windowNotFound: return "The window is no longer available."
        case .cropFailed: return "The selected area could not be cropped."
        }
    }
}

enum Permissions {
    static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards it returns false silently.
    @discardableResult
    static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    static func openScreenRecordingSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        NSWorkspace.shared.open(url)
    }

    /// macOS only applies a newly granted Screen Recording permission to a fresh process,
    /// so offer to restart Blink after the user has switched it on.
    @MainActor
    static func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", path]
        do {
            try task.run()
            Logger.shared.log("Relaunching to pick up Screen Recording permission")
            NSApp.terminate(nil)
        } catch {
            Logger.shared.error("Relaunch failed: \(error)")
            Notifier.showError("Could not restart Blink. Quit it and open it again.")
        }
    }
}

// MARK: - Geometry helpers

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    /// Height of the primary display — the reference for flipping between Cocoa (bottom-left)
    /// and Quartz/ScreenCaptureKit (top-left) global coordinates. NOT the union of all screens.
    static var primaryHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? 0
    }

    static var withMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }
}

enum Geometry {
    /// Cocoa global rect -> Quartz global rect (top-left origin).
    static func quartzRect(fromCocoa rect: NSRect) -> CGRect {
        CGRect(x: rect.minX, y: NSScreen.primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Quartz global rect -> Cocoa global rect.
    static func cocoaRect(fromQuartz rect: CGRect) -> NSRect {
        NSRect(x: rect.minX, y: NSScreen.primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A frozen image of one display, used for area selection.
struct DisplaySnapshot {
    let screen: NSScreen
    let frame: NSRect   // Cocoa global coordinates
    let image: CGImage

    var scale: CGFloat { CGFloat(image.width) / max(frame.width, 1) }

    /// Crops a rect given in Cocoa global coordinates.
    func crop(globalRect: NSRect) -> CGImage? {
        let local = globalRect.intersection(frame)
        guard !local.isEmpty else { return nil }
        let pixelRect = CGRect(
            x: (local.minX - frame.minX) * scale,
            y: (frame.maxY - local.maxY) * scale,
            width: local.width * scale,
            height: local.height * scale
        ).integral
        return image.cropping(to: pixelRect)
    }
}

/// Thin wrapper around ScreenCaptureKit.
@MainActor
final class CaptureEngine {
    static let shared = CaptureEngine()

    /// Windows of our own that must never appear in a capture (floating previews, recording frame…).
    var excludedWindowNumbers: () -> Set<CGWindowID> = { [] }

    private func content() async throws -> SCShareableContent {
        guard Permissions.hasScreenRecording else { throw CaptureError.permissionDenied }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    /// Blink's floating chrome (capture bar, previews, toasts, capture frames). Its regular windows,
    /// like the editor, are captured like any other app's — you can screenshot the editor.
    private func excludedWindows(in content: SCShareableContent) -> [SCWindow] {
        let excluded = excludedWindowNumbers()
        return content.windows.filter { excluded.contains($0.windowID) }
    }

    /// The first ScreenCaptureKit query after launch is noticeably slower; do it ahead of time.
    func prewarm() {
        guard Permissions.hasScreenRecording else { return }
        Task { _ = try? await content() }
    }

    func snapshot(screens: [NSScreen]) async throws -> [DisplaySnapshot] {
        let content = try await content()
        // Capture all displays at the same time rather than one after another.
        var tasks: [(NSScreen, Task<CGImage?, Error>)] = []
        for screen in screens {
            tasks.append((screen, Task { try await self.captureDisplayImage(of: screen, content: content, cursor: false) }))
        }
        var result: [DisplaySnapshot] = []
        for (screen, task) in tasks {
            guard let image = try await task.value else { continue }
            result.append(DisplaySnapshot(screen: screen, frame: screen.frame, image: image))
        }
        if result.isEmpty { throw CaptureError.displayNotFound }
        return result
    }

    func captureScreen(_ screen: NSScreen) async throws -> CGImage {
        let content = try await content()
        guard let image = try await captureDisplayImage(of: screen, content: content, cursor: Settings.includeCursor) else {
            throw CaptureError.displayNotFound
        }
        return image
    }

    private func captureDisplayImage(of screen: NSScreen, content: SCShareableContent, cursor: Bool) async throws -> CGImage? {
        guard let displayID = screen.displayID,
              let display = content.displays.first(where: { $0.displayID == displayID }) else {
            Logger.shared.error("No SCDisplay for screen \(screen.localizedName)")
            return nil
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows(in: content))
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = Int((screen.frame.width * scale).rounded())
        config.height = Int((screen.frame.height * scale).rounded())
        config.captureResolution = .best
        config.showsCursor = cursor
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Captures a single window with its own content only (other windows on top are ignored).
    func captureWindow(id: CGWindowID) async throws -> (image: CGImage, scale: CGFloat) {
        let content = try await content()
        guard let window = content.windows.first(where: { $0.windowID == id }) else {
            throw CaptureError.windowNotFound
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((filter.contentRect.width * scale).rounded()))
        config.height = max(1, Int((filter.contentRect.height * scale).rounded()))
        config.captureResolution = .best
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = !Settings.windowShadow
        config.shouldBeOpaque = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (image, max(1, scale))
    }

    /// For video recording: the SCDisplay behind an NSScreen.
    func display(for screen: NSScreen) async throws -> (SCDisplay, [SCWindow]) {
        let content = try await content()
        guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else {
            throw CaptureError.displayNotFound
        }
        return (display, excludedWindows(in: content))
    }

    /// Filter for recordings: excludes Blink as a whole, so toasts or previews that appear
    /// *during* the recording are kept out too (a window list would be fixed at start).
    func recordingFilter(for screen: NSScreen) async throws -> SCContentFilter {
        let content = try await content()
        guard let id = screen.displayID, let display = content.displays.first(where: { $0.displayID == id }) else {
            throw CaptureError.displayNotFound
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        if ownApps.isEmpty {
            return SCContentFilter(display: display, excludingWindows: excludedWindows(in: content))
        }
        // Exclude Blink as a whole (so toasts or previews appearing mid-recording stay out), but
        // keep its regular windows that are open now, such as an editor being recorded.
        let excluded = excludedWindowNumbers()
        let keep = content.windows.filter {
            $0.owningApplication?.processID == ownPID && $0.windowLayer == 0 && !excluded.contains($0.windowID)
        }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: keep)
    }
}

/// Visible, normal app windows in front-to-back order, in Cocoa global coordinates.
struct OnScreenWindow {
    let id: CGWindowID
    let frame: NSRect
    let title: String
    let ownerName: String
}

enum WindowList {
    static func visibleWindows() -> [OnScreenWindow] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        // Normal-level windows only (Blink's own floating chrome sits above that level, so the
        // editor can be picked but the capture bar and previews can't).
        return info.compactMap { dict in
            guard let layer = dict[kCGWindowLayer as String] as? Int, layer == 0,
                  let id = dict[kCGWindowNumber as String] as? CGWindowID,
                  let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 40, bounds.height > 40 else { return nil }
            let alpha = dict[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.01 else { return nil }
            let owner = dict[kCGWindowOwnerName as String] as? String ?? ""
            let title = dict[kCGWindowName as String] as? String ?? ""
            return OnScreenWindow(id: id, frame: Geometry.cocoaRect(fromQuartz: bounds), title: title, ownerName: owner)
        }
    }
}
