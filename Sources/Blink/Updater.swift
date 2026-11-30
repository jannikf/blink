import Cocoa
import Security

/// Self-updater backed by GitHub Releases.
///
/// Checks the latest release of the repository, and if it is newer, offers to install it. The
/// downloaded app is only installed if it is signed with Blink's Developer ID (team below) and
/// notarized by Apple — the same identity every release uses, so the Screen Recording
/// permission carries over to the new version.
@MainActor
final class Updater {
    static let shared = Updater()

    private static let repository = "jannikf/blink"
    nonisolated private static let teamID = "37GC6X887W"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    /// Only a Developer ID build of Blink from our team, notarized by Apple, is accepted.
    nonisolated private static let requirement = """
        anchor apple generic and identifier "com.blink.app" \
        and certificate leaf[subject.OU] = "\(teamID)" \
        and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
        and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
        and notarized
        """

    struct Release {
        let version: String
        let notes: String
        let page: URL
        let zip: URL
    }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
    }

    private(set) var isBusy = false
    private var timer: Timer?

    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    /// Local builds from build.sh carry this flag; they are not checked automatically, so a
    /// development build isn't replaced by the published release behind your back.
    private var isDevelopmentBuild: Bool { Bundle.main.infoDictionary?["BlinkDevelopmentBuild"] as? Bool ?? false }

    // MARK: - Scheduling

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { Updater.shared.checkIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.checkIfDue() }
    }

    private func checkIfDue() {
        guard Settings.automaticallyCheckForUpdates, !isDevelopmentBuild else { return }
        let last = UserDefaults.standard.object(forKey: SettingsKey.lastUpdateCheck) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.checkInterval || Settings.updaterInstallWithoutPrompt else { return }
        check(userInitiated: false)
    }

    // MARK: - Check

    func check(userInitiated: Bool) {
        guard !isBusy else {
            if userInitiated { Notifier.showToast("Already checking for updates…", symbol: "arrow.triangle.2.circlepath") }
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                if userInitiated { Notifier.showToast("Checking for updates…", symbol: "arrow.triangle.2.circlepath", duration: nil) }
                let release = try await fetchLatestRelease()
                UserDefaults.standard.set(Date(), forKey: SettingsKey.lastUpdateCheck)
                if userInitiated { Notifier.hideToast() }
                Logger.shared.log("Update check: current \(currentVersion), latest \(release.version)")

                guard Self.isVersion(release.version, newerThan: currentVersion) else {
                    if userInitiated {
                        await showAlert(title: "Blink is up to date",
                                        text: "You have the latest version, \(currentVersion).", buttons: ["OK"])
                    }
                    return
                }
                if !userInitiated, UserDefaults.standard.string(forKey: SettingsKey.skippedUpdateVersion) == release.version { return }

                if !Settings.updaterInstallWithoutPrompt {
                    switch await askToInstall(release, allowSkip: !userInitiated) {
                    case .alertFirstButtonReturn: break
                    case .alertThirdButtonReturn:
                        UserDefaults.standard.set(release.version, forKey: SettingsKey.skippedUpdateVersion)
                        return
                    default: return
                    }
                }
                try await install(release)
            } catch {
                Notifier.hideToast()
                Logger.shared.error("Update failed: \(error.localizedDescription)")
                if userInitiated {
                    await showAlert(title: "Couldn't update Blink", text: error.localizedDescription, buttons: ["OK"])
                }
            }
        }
    }

    private func fetchLatestRelease() async throws -> Release {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Response: Decodable { let tag_name: String; let body: String?; let html_url: URL; let assets: [Asset] }

        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Blink/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.message("No response from GitHub.") }
        if http.statusCode == 404 { throw UpdateError.message("No releases have been published yet.") }
        guard http.statusCode == 200 else { throw UpdateError.message("GitHub answered with status \(http.statusCode).") }

        let r = try JSONDecoder().decode(Response.self, from: data)
        let version = r.tag_name.hasPrefix("v") ? String(r.tag_name.dropFirst()) : r.tag_name
        guard let zip = r.assets.first(where: { $0.name.hasSuffix(".zip") })?.browser_download_url else {
            throw UpdateError.message("Release \(version) has no app download.")
        }
        return Release(version: version, notes: r.body ?? "", page: r.html_url, zip: zip)
    }

    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Install

    private func install(_ release: Release) async throws {
        if ScreenRecorder.shared.state != .idle || TimeLapseManager.shared.state != .idle {
            throw UpdateError.message("Finish the current recording first, then check for updates again.")
        }
        let target = Bundle.main.bundleURL
        if target.path.contains("/AppTranslocation/") {
            throw UpdateError.message("Move Blink to your Applications folder first, then open it from there.")
        }
        let parent = target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            NSWorkspace.shared.open(release.page)
            throw UpdateError.message("Blink can't write to \(parent.path). Download version \(release.version) from the page that just opened.")
        }

        Notifier.showToast("Downloading Blink \(release.version)…", symbol: "arrow.down.circle", duration: nil)
        // A staging folder on the same volume as the app, so the final swap is a rename.
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: target, create: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        let (downloaded, response) = try await URLSession.shared.download(from: release.zip)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError.message("The download failed.")
        }
        let zip = staging.appendingPathComponent("Blink.zip")
        try FileManager.default.moveItem(at: downloaded, to: zip)

        Notifier.showToast("Verifying Blink \(release.version)…", symbol: "checkmark.shield", duration: nil)
        let newApp = try await Task.detached(priority: .userInitiated) { () throws -> URL in
            try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, staging.path])
            let app = staging.appendingPathComponent("Blink.app")
            try Self.verify(app)
            return app
        }.value

        let newVersion = Bundle(url: newApp)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard Self.isVersion(newVersion, newerThan: currentVersion) else {
            throw UpdateError.message("The download is version \(newVersion), not newer than \(currentVersion).")
        }

        _ = try FileManager.default.replaceItemAt(target, withItemAt: newApp)
        Logger.shared.log("Installed Blink \(newVersion) at \(target.path); relaunching")
        Notifier.showToast("Blink \(newVersion) installed — restarting…", symbol: "checkmark.circle.fill", duration: nil)
        relaunch(target)
    }

    /// Checks the code signature against `requirement`. Throws with the reason if it fails.
    nonisolated private static func verify(_ app: URL) throws {
        var code: SecStaticCode?
        var req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw UpdateError.message("The downloaded app is damaged.")
        }
        guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else {
            throw UpdateError.message("Internal error: invalid signature requirement.")
        }
        var cfError: Unmanaged<CFError>?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        let status = SecStaticCodeCheckValidityWithErrors(code, flags, req, &cfError)
        guard status == errSecSuccess else {
            let reason = (cfError?.takeRetainedValue()).map { CFErrorCopyDescription($0) as String } ?? "error \(status)"
            throw UpdateError.message("The download isn't signed and notarized by Blink's developer, so it wasn't installed (\(reason)).")
        }
    }

    nonisolated private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.message("Couldn't unpack the download.") }
    }

    /// Waits for this process to exit, then opens the new app.
    private func relaunch(_ app: URL) {
        let script = "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$0\""
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, app.path]
        do {
            try p.run()
        } catch {
            Notifier.showError("Blink was updated. Please open it again.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { NSApp.terminate(nil) }
    }

    // MARK: - Alerts

    private func askToInstall(_ release: Release, allowSkip: Bool) async -> NSApplication.ModalResponse {
        let notes = release.notes
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return await runModal { alert in
            alert.messageText = "Blink \(release.version) is available"
            alert.informativeText = "You have version \(self.currentVersion). Blink will restart to finish the update."
            alert.addButton(withTitle: "Install and Restart")
            alert.addButton(withTitle: "Later")
            if allowSkip { alert.addButton(withTitle: "Skip This Version") }
            if !notes.isEmpty {
                let scroll = NSTextView.scrollableTextView()
                scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 150)
                scroll.borderType = .bezelBorder
                if let text = scroll.documentView as? NSTextView {
                    text.isEditable = false
                    text.font = .systemFont(ofSize: 12)
                    text.textContainerInset = NSSize(width: 4, height: 6)
                    text.string = notes
                }
                alert.accessoryView = scroll
            }
        }
    }

    @discardableResult
    private func showAlert(title: String, text: String, buttons: [String]) async -> NSApplication.ModalResponse {
        await runModal { alert in
            alert.messageText = title
            alert.informativeText = text
            buttons.forEach { alert.addButton(withTitle: $0) }
        }
    }

    /// Runs an alert from the run loop rather than inside a Task/GCD block: a modal loop there
    /// would stop the main queue from draining (no hotkeys) until it's dismissed.
    private func runModal(_ configure: @escaping (NSAlert) -> Void) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.icon = NSApp.applicationIconImage
                    configure(alert)
                    NSApp.activate()
                    continuation.resume(returning: alert.runModal())
                }
            }
        }
    }
}
