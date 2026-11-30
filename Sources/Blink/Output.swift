import AVFoundation
import Cocoa
import ImageIO
import UniformTypeIdentifiers

/// One entry in the capture history.
struct CaptureItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case image, video }

    let id: UUID
    var fileURL: URL
    let date: Date
    let kind: Kind
    var pixelWidth: Int
    var pixelHeight: Int
    /// Pixels per point at capture time (2 on Retina) — keeps annotation sizes consistent.
    var scale: Double

    var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }
    var isInternal: Bool { fileURL.path.hasPrefix(Settings.internalCapturesDirectory.path) }
}

/// Persistent list of recent captures (newest first).
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var items: [CaptureItem] = []
    /// Bumped whenever a file's pixels change, so views reload thumbnails.
    @Published private(set) var revision = 0
    private let storeURL = Settings.applicationSupportDirectory.appendingPathComponent("history.json")
    private let thumbnailCache = NSCache<NSURL, NSImage>()

    private init() {
        if let data = try? Data(contentsOf: storeURL),
           let decoded = try? JSONDecoder().decode([CaptureItem].self, from: data) {
            items = decoded.filter(\.fileExists)
        }
    }

    func add(_ item: CaptureItem) {
        items.insert(item, at: 0)
        prune()
        persist()
    }

    func update(_ item: CaptureItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        thumbnailCache.removeObject(forKey: item.fileURL as NSURL)
        revision += 1
        persist()
    }

    func invalidateThumbnail(for url: URL) {
        thumbnailCache.removeObject(forKey: url as NSURL)
        revision += 1
    }

    /// Removes from history; internal files (not in the user's folder) are deleted as well.
    func remove(_ item: CaptureItem, deleteFile: Bool = false) {
        items.removeAll { $0.id == item.id }
        if deleteFile || item.isInternal {
            try? FileManager.default.trashItem(at: item.fileURL, resultingItemURL: nil)
        }
        persist()
    }

    func clear() {
        for item in items where item.isInternal { try? FileManager.default.removeItem(at: item.fileURL) }
        items.removeAll()
        persist()
    }

    func refreshMissingFiles() {
        let before = items.count
        items.removeAll { !$0.fileExists }
        if items.count != before { persist() }
    }

    private func prune() {
        let limit = Settings.historyLimit
        guard items.count > limit else { return }
        for item in items[limit...] where item.isInternal {
            try? FileManager.default.removeItem(at: item.fileURL)
        }
        items = Array(items.prefix(limit))
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(items)
            try data.write(to: storeURL, options: .atomic)
        } catch {
            Logger.shared.error("Failed to save history: \(error)")
        }
    }

    // MARK: Thumbnails

    func thumbnail(for item: CaptureItem, maxPixel: CGFloat = 480) -> NSImage? {
        if let cached = thumbnailCache.object(forKey: item.fileURL as NSURL) { return cached }
        let image: NSImage?
        switch item.kind {
        case .image: image = ImageIOHelpers.thumbnail(url: item.fileURL, maxPixel: maxPixel)
        case .video: image = ImageIOHelpers.videoThumbnail(url: item.fileURL, maxPixel: maxPixel)
        }
        if let image { thumbnailCache.setObject(image, forKey: item.fileURL as NSURL) }
        return image
    }
}

enum ImageIOHelpers {
    static func encode(_ image: CGImage, format: ImageFormat, scale: CGFloat, quality: Double? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else { return nil }
        var props: [CFString: Any] = [
            // Correct DPI makes Retina captures show at their real size in Preview, Keynote, browsers…
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format != .png { props[kCGImageDestinationLossyCompressionQuality] = quality ?? Settings.jpegQuality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func pngData(_ image: CGImage, scale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func load(url: URL) -> (CGImage, CGFloat)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = props?[kCGImagePropertyDPIWidth] as? Double ?? 72
        return (image, max(1, CGFloat(dpi / 72).rounded()))
    }

    static func thumbnail(url: URL, maxPixel: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func videoThumbnail(url: URL, maxPixel: CGFloat) -> NSImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        guard let cg = try? generator.copyCGImage(at: CMTime(seconds: 0.1, preferredTimescale: 600), actualTime: nil) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

/// Handles everything that happens after pixels are captured: encode, save, copy, sound,
/// history, preview and (optionally) opening the editor.
@MainActor
final class OutputManager {
    static let shared = OutputManager()

    /// File names handed out but not written yet (saving happens in the background).
    private var reservedURLs: Set<URL> = []

    /// Plays the shutter at once, then encodes and writes off the main thread so the UI never waits
    /// for PNG compression or a slow (e.g. cloud-synced) save folder.
    func deliver(image: CGImage, scale: CGFloat) {
        let format = Settings.imageFormat
        let quality = Settings.jpegQuality
        let copy = Settings.copyToClipboard
        let url = reserveOutputURL(fileExtension: format.fileExtension)
        playShutter()

        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Data?, Error> in
                guard let data = ImageIOHelpers.encode(image, format: format, scale: scale, quality: quality) else {
                    return .failure(CocoaError(.fileWriteUnknown))
                }
                // The clipboard always gets PNG; reuse the file's bytes when they already are PNG.
                let png = copy ? (format == .png ? data : ImageIOHelpers.pngData(image, scale: scale)) : nil
                do {
                    try data.write(to: url, options: .atomic)
                    return .success(png)
                } catch {
                    return .failure(error)
                }
            }.value
            self.reservedURLs.remove(url)

            let png: Data?
            switch result {
            case .failure(let error):
                Logger.shared.error("Saving to \(url.path) failed: \(error)")
                Notifier.showError("Could not save the screenshot: \(error.localizedDescription)")
                return
            case .success(let data):
                png = data
            }
            Logger.shared.log("Saved \(image.width)×\(image.height) capture to \(url.path)")

            if let png { self.writeToPasteboard(png: png, image: image, scale: scale) }

            let item = CaptureItem(id: UUID(), fileURL: url, date: Date(), kind: .image,
                                   pixelWidth: image.width, pixelHeight: image.height, scale: Double(scale))
            HistoryStore.shared.add(item)

            if Settings.openEditorAfterCapture {
                EditorWindowController.open(item: item)
            } else if Settings.showPreview {
                PreviewManager.shared.show(item)
            }
        }
    }

    private func reserveOutputURL(fileExtension ext: String) -> URL {
        var url = Settings.uniqueOutputURL(fileExtension: ext)
        if reservedURLs.contains(url) {
            let base = url.deletingPathExtension().lastPathComponent
            let dir = url.deletingLastPathComponent()
            var n = 2
            repeat {
                url = dir.appendingPathComponent("\(base) (\(n)).\(ext)")
                n += 1
            } while reservedURLs.contains(url) || FileManager.default.fileExists(atPath: url.path)
        }
        reservedURLs.insert(url)
        return url
    }

    func deliverVideo(at url: URL) {
        Task {
            var size = CGSize.zero
            if let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
               let natural = try? await track.load(.naturalSize) {
                size = natural
            }
            let item = CaptureItem(id: UUID(), fileURL: url, date: Date(), kind: .video,
                                   pixelWidth: Int(size.width), pixelHeight: Int(size.height), scale: 1)
            HistoryStore.shared.add(item)
            playSound(named: "end_record")
            if Settings.showPreview {
                PreviewManager.shared.show(item)
            } else {
                Notifier.showToast("Recording saved", symbol: "checkmark.circle.fill")
            }
        }
    }

    // MARK: Clipboard

    func copyImage(_ image: CGImage, scale: CGFloat) {
        guard let png = ImageIOHelpers.pngData(image, scale: scale) else { return }
        writeToPasteboard(png: png, image: image, scale: scale)
    }

    private func writeToPasteboard(png: Data, image: CGImage, scale: CGFloat) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        // Some older apps only understand TIFF; include it for reasonably sized images only.
        if image.width * image.height <= 3_000_000,
           let tiff = NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pb.writeObjects([item])
    }

    func copy(item: CaptureItem) {
        switch item.kind {
        case .image:
            if let (image, scale) = ImageIOHelpers.load(url: item.fileURL) {
                copyImage(image, scale: scale)
                Notifier.showToast("Copied to clipboard", symbol: "doc.on.clipboard")
            }
        case .video:
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([item.fileURL as NSURL])
            Notifier.showToast("Video file copied", symbol: "doc.on.clipboard")
        }
    }

    func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// Moves an internally stored capture into the user's save folder.
    @discardableResult
    func saveToUserFolder(_ item: CaptureItem) -> CaptureItem {
        guard item.isInternal else { return item }
        let dest = Settings.deduplicated(Settings.saveDirectory.appendingPathComponent(item.fileURL.lastPathComponent))
        do {
            try FileManager.default.moveItem(at: item.fileURL, to: dest)
            var updated = item
            updated.fileURL = dest
            HistoryStore.shared.update(updated)
            Notifier.showToast("Saved to \(dest.deletingLastPathComponent().lastPathComponent)", symbol: "folder")
            return updated
        } catch {
            Notifier.showError("Could not save: \(error.localizedDescription)")
            return item
        }
    }

    func saveAs(_ item: CaptureItem) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = item.fileURL.lastPathComponent
        panel.directoryURL = Settings.saveDirectory
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: item.fileURL, to: url)
        } catch {
            Notifier.showError("Could not save: \(error.localizedDescription)")
        }
    }

    // MARK: Sound

    func playShutter() { playSound(named: "Screen Capture") }

    func playSound(named name: String) {
        guard Settings.playSound else { return }
        let dir = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
        for ext in ["aif", "caf"] {
            let path = dir + name + "." + ext
            if FileManager.default.fileExists(atPath: path), let sound = NSSound(contentsOfFile: path, byReference: true) {
                sound.play()
                return
            }
        }
        NSSound(named: "Tink")?.play()
    }
}
