import Foundation

/// Thread-safe file logger writing to ~/Library/Logs/Blink/blink.log.
///
/// Deliberately does NOT install signal handlers: doing work inside a signal handler is
/// unsafe and swallowing fatal signals prevents macOS from writing a crash report.
/// Real crashes now end up in ~/Library/Logs/DiagnosticReports where they belong.
final class Logger: @unchecked Sendable {
    static let shared = Logger()

    let logURL: URL
    private let queue = DispatchQueue(label: "blink.logger")
    private var fileHandle: FileHandle?
    private let dateFormatter: DateFormatter
    private let maxBytes: UInt64 = 1_000_000

    private init() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Blink", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        logURL = logsDir.appendingPathComponent("blink.log")

        dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"

        // Trim BEFORE opening the handle, so the handle points at the file that stays on disk.
        trimIfNeeded()
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        fileHandle = try? FileHandle(forWritingTo: logURL)
        _ = try? fileHandle?.seekToEnd()

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        log("Blink \(version) launched (PID \(ProcessInfo.processInfo.processIdentifier), macOS \(ProcessInfo.processInfo.operatingSystemVersionString))")
    }

    func log(_ message: String, level: String = "INFO", file: String = #fileID, line: Int = #line) {
        let date = Date()
        let filename = (file as NSString).lastPathComponent
        queue.async { [self] in
            let entry = "[\(dateFormatter.string(from: date))] [\(level)] [\(filename):\(line)] \(message)\n"
            guard let data = entry.data(using: .utf8) else { return }
            // `write(contentsOf:)` throws instead of raising an Objective-C exception (e.g. disk full).
            try? fileHandle?.write(contentsOf: data)
        }
    }

    func error(_ message: String, file: String = #fileID, line: Int = #line) {
        log(message, level: "ERROR", file: file, line: line)
    }

    func installExceptionLogging() {
        NSSetUncaughtExceptionHandler { exception in
            let text = "Uncaught exception: \(exception.name.rawValue) — \(exception.reason ?? "no reason")\n"
                + exception.callStackSymbols.joined(separator: "\n")
            Logger.shared.error(text)
            Logger.shared.flush()
        }
        // Let AppKit crash on exceptions (instead of limping on in a corrupt state) so a crash report is written.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
    }

    func flush() {
        queue.sync { try? fileHandle?.synchronize() }
    }

    private func trimIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attrs[.size] as? UInt64, size > maxBytes,
              let content = try? String(contentsOf: logURL, encoding: .utf8) else { return }
        let trimmed = content.components(separatedBy: "\n").suffix(2000).joined(separator: "\n")
        try? trimmed.write(to: logURL, atomically: true, encoding: .utf8)
    }
}
