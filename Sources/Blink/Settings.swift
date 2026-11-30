import Cocoa
import UniformTypeIdentifiers

enum ImageFormat: String, CaseIterable, Identifiable {
    case png, jpeg, heic

    var id: String { rawValue }
    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        }
    }
    var displayName: String { rawValue.uppercased() }
}

/// Central list of UserDefaults keys. SwiftUI views use these with @AppStorage;
/// non-UI code reads them through `Settings`.
enum SettingsKey {
    static let saveToFile = "saveToFile"
    static let copyToClipboard = "copyToClipboard"
    static let showPreview = "showPreview"
    static let previewDuration = "previewDuration"
    static let openEditorAfterCapture = "openEditorAfterCapture"
    static let playSound = "playSound"
    static let imageFormat = "imageFormat"
    static let jpegQuality = "jpegQuality"
    static let filenamePrefix = "filenamePrefix"
    static let includeCursor = "includeCursor"
    static let windowShadow = "windowShadow"
    static let showMagnifier = "showMagnifier"
    static let saveDirectoryPath = "saveDirectoryPath"
    static let legacySaveBookmark = "saveLocationBookmark"
    static let timeLapseInterval = "timeLapseInterval"
    static let recordShowClicks = "recordShowClicks"
    static let recordSystemAudio = "recordSystemAudio"
    static let recordMicrophone = "recordMicrophone"
    static let showWindowOnLaunch = "showWindowOnLaunch"
    static let historyLimit = "historyLimit"
    static let automaticallyCheckForUpdates = "automaticallyCheckForUpdates"
    static let lastUpdateCheck = "lastUpdateCheck"
    static let skippedUpdateVersion = "skippedUpdateVersion"
    /// Hidden, for testing the updater end to end: check at launch and install without asking.
    static let updaterInstallWithoutPrompt = "updaterInstallWithoutPrompt"
}

enum Settings {
    private static var defaults: UserDefaults { .standard }

    static var automaticallyCheckForUpdates: Bool { defaults.bool(forKey: SettingsKey.automaticallyCheckForUpdates) }
    static var updaterInstallWithoutPrompt: Bool { defaults.bool(forKey: SettingsKey.updaterInstallWithoutPrompt) }

    static func registerDefaults() {
        defaults.register(defaults: [
            SettingsKey.saveToFile: true,
            SettingsKey.copyToClipboard: true,
            SettingsKey.showPreview: true,
            SettingsKey.previewDuration: 6.0,
            SettingsKey.openEditorAfterCapture: false,
            SettingsKey.playSound: true,
            SettingsKey.imageFormat: ImageFormat.png.rawValue,
            SettingsKey.jpegQuality: 0.9,
            SettingsKey.filenamePrefix: "Screenshot",
            SettingsKey.includeCursor: false,
            SettingsKey.windowShadow: true,
            SettingsKey.showMagnifier: true,
            SettingsKey.timeLapseInterval: 5.0,
            SettingsKey.recordShowClicks: true,
            SettingsKey.recordSystemAudio: false,
            SettingsKey.recordMicrophone: false,
            SettingsKey.showWindowOnLaunch: true,
            SettingsKey.historyLimit: 60,
            SettingsKey.automaticallyCheckForUpdates: true,
        ])
        migrateLegacySaveLocation()
    }

    static var saveToFile: Bool { defaults.bool(forKey: SettingsKey.saveToFile) }
    static var copyToClipboard: Bool { defaults.bool(forKey: SettingsKey.copyToClipboard) }
    static var showPreview: Bool { defaults.bool(forKey: SettingsKey.showPreview) }
    static var previewDuration: Double { max(2, defaults.double(forKey: SettingsKey.previewDuration)) }
    static var openEditorAfterCapture: Bool { defaults.bool(forKey: SettingsKey.openEditorAfterCapture) }
    static var playSound: Bool { defaults.bool(forKey: SettingsKey.playSound) }
    static var imageFormat: ImageFormat {
        ImageFormat(rawValue: defaults.string(forKey: SettingsKey.imageFormat) ?? "") ?? .png
    }
    static var jpegQuality: Double { min(1, max(0.1, defaults.double(forKey: SettingsKey.jpegQuality))) }
    static var filenamePrefix: String {
        let raw = (defaults.string(forKey: SettingsKey.filenamePrefix) ?? "").trimmingCharacters(in: .whitespaces)
        let cleaned = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return cleaned.isEmpty ? "Screenshot" : cleaned
    }
    static var includeCursor: Bool { defaults.bool(forKey: SettingsKey.includeCursor) }
    static var windowShadow: Bool { defaults.bool(forKey: SettingsKey.windowShadow) }
    static var showMagnifier: Bool { defaults.bool(forKey: SettingsKey.showMagnifier) }
    static var timeLapseInterval: Double {
        get { max(0.5, defaults.double(forKey: SettingsKey.timeLapseInterval)) }
        set { defaults.set(newValue, forKey: SettingsKey.timeLapseInterval) }
    }
    static var recordShowClicks: Bool { defaults.bool(forKey: SettingsKey.recordShowClicks) }
    static var recordSystemAudio: Bool { defaults.bool(forKey: SettingsKey.recordSystemAudio) }
    static var recordMicrophone: Bool { defaults.bool(forKey: SettingsKey.recordMicrophone) }
    static var showWindowOnLaunch: Bool { defaults.bool(forKey: SettingsKey.showWindowOnLaunch) }
    static var historyLimit: Int { max(10, defaults.integer(forKey: SettingsKey.historyLimit)) }

    // MARK: - Save location

    static var defaultSaveDirectory: URL {
        FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    /// Folder for user-visible output. Falls back to the Desktop if the chosen folder vanished.
    static var saveDirectory: URL {
        get {
            if let path = defaults.string(forKey: SettingsKey.saveDirectoryPath) {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                    return URL(fileURLWithPath: path, isDirectory: true)
                }
                Logger.shared.error("Save folder \(path) is missing — falling back to Desktop")
            }
            return defaultSaveDirectory
        }
        set {
            if newValue.standardizedFileURL == defaultSaveDirectory.standardizedFileURL {
                defaults.removeObject(forKey: SettingsKey.saveDirectoryPath)
            } else {
                defaults.set(newValue.path, forKey: SettingsKey.saveDirectoryPath)
            }
        }
    }

    /// Blink is not sandboxed, so security-scoped bookmarks are unnecessary. Convert the old bookmark once.
    private static func migrateLegacySaveLocation() {
        guard let data = defaults.data(forKey: SettingsKey.legacySaveBookmark) else { return }
        var stale = false
        if let url = (try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)) {
            defaults.set(url.path, forKey: SettingsKey.saveDirectoryPath)
            Logger.shared.log("Migrated save location to \(url.path)")
        }
        defaults.removeObject(forKey: SettingsKey.legacySaveBookmark)
    }

    /// Internal storage for captures that are not saved to the user's folder
    /// (they still need a file for history, drag & drop and the editor).
    static var internalCapturesDirectory: URL {
        let dir = applicationSupportDirectory.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("Blink", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Directory where a new capture should be written.
    static var outputDirectory: URL { saveToFile ? saveDirectory : internalCapturesDirectory }

    /// "Screenshot 2026-11-30 at 08.13.22.png", de-duplicated if a file already exists.
    static func uniqueOutputURL(prefix: String? = nil, fileExtension: String, in directory: URL? = nil) -> URL {
        let dir = directory ?? outputDirectory
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix ?? filenamePrefix) \(formatter.string(from: Date()))"
        return deduplicated(dir.appendingPathComponent("\(base).\(fileExtension)"))
    }

    /// Appends " (2)", " (3)"… until the URL does not collide with an existing file.
    static func deduplicated(_ url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var candidate = url
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base) (\(counter))").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }
}
