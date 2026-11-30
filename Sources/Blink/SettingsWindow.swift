import Cocoa
import ServiceManagement
import SwiftUI

/// The settings sections, shown as a page inside the main window.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, output, shortcuts, recording, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .output: return "Output"
        case .shortcuts: return "Shortcuts"
        case .recording: return "Recording"
        case .about: return "About"
        }
    }
}

struct SettingsView: View {
    @Binding var tab: SettingsTab

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $tab) {
                ForEach(SettingsTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 18)
            .padding(.bottom, 6)

            ZStack {
                Group {
                    switch tab {
                    case .general: GeneralSettings()
                    case .output: OutputSettings()
                    case .shortcuts: ShortcutSettings()
                    case .recording: RecordingSettings()
                    case .about: AboutSettings()
                    }
                }
                .id(tab)
                .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.18), value: tab)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}

private struct GeneralSettings: View {
    @AppStorage(SettingsKey.showPreview) private var showPreview = true
    @AppStorage(SettingsKey.previewDuration) private var previewDuration = 6.0
    @AppStorage(SettingsKey.openEditorAfterCapture) private var openEditor = false
    @AppStorage(SettingsKey.copyToClipboard) private var copyToClipboard = true
    @AppStorage(SettingsKey.saveToFile) private var saveToFile = true
    @AppStorage(SettingsKey.playSound) private var playSound = true
    @AppStorage(SettingsKey.showWindowOnLaunch) private var showWindowOnLaunch = true
    @AppStorage(SettingsKey.includeCursor) private var includeCursor = false
    @AppStorage(SettingsKey.windowShadow) private var windowShadow = true
    @AppStorage(SettingsKey.showMagnifier) private var showMagnifier = true
    @AppStorage(SettingsKey.automaticallyCheckForUpdates) private var autoUpdate = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("After capture") {
                Toggle("Copy to clipboard", isOn: $copyToClipboard)
                Toggle("Save to folder", isOn: $saveToFile)
                    .help("When off, captures are kept in Blink's history only — you can still save them from the preview or the Blink window.")
                Toggle("Open the editor immediately", isOn: $openEditor)
                Toggle("Show floating preview", isOn: $showPreview).disabled(openEditor)
                if showPreview && !openEditor {
                    HStack {
                        Text("Preview stays for")
                        Slider(value: $previewDuration, in: 3...20, step: 1)
                        Text("\(Int(previewDuration)) s").monospacedDigit().frame(width: 36, alignment: .trailing)
                    }
                }
                Toggle("Play sound", isOn: $playSound)
            }
            Section("Capture") {
                Toggle("Show magnifier while selecting", isOn: $showMagnifier)
                Toggle("Include mouse pointer in full-screen captures", isOn: $includeCursor)
                Toggle("Include window shadow", isOn: $windowShadow)
            }
            Section("App") {
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        do {
                            if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            Notifier.showError("Could not change the login item: \(error.localizedDescription)")
                        }
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
                ))
                Toggle("Show the capture bar when Blink starts", isOn: $showWindowOnLaunch)
                Toggle("Automatically check for updates", isOn: $autoUpdate)
            }
        }
        .formStyle(.grouped)
    }
}

private struct OutputSettings: View {
    @AppStorage(SettingsKey.imageFormat) private var format = ImageFormat.png.rawValue
    @AppStorage(SettingsKey.jpegQuality) private var quality = 0.9
    @AppStorage(SettingsKey.filenamePrefix) private var prefix = "Screenshot"
    @AppStorage(SettingsKey.historyLimit) private var historyLimit = 60
    @State private var folder = Settings.saveDirectory

    var body: some View {
        Form {
            Section("Save location") {
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path)).resizable().frame(width: 20, height: 20)
                    Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { chooseFolder() }
                    Button {
                        NSWorkspace.shared.open(folder)
                    } label: { Image(systemName: "arrow.up.forward.app") }
                    .help("Open in Finder")
                }
                if folder.standardizedFileURL != Settings.defaultSaveDirectory.standardizedFileURL {
                    Button("Reset to Desktop") {
                        Settings.saveDirectory = Settings.defaultSaveDirectory
                        folder = Settings.saveDirectory
                    }
                }
            }
            Section("File") {
                Picker("Format", selection: $format) {
                    ForEach(ImageFormat.allCases) { Text($0.displayName).tag($0.rawValue) }
                }
                if format != ImageFormat.png.rawValue {
                    HStack {
                        Text("Quality")
                        Slider(value: $quality, in: 0.3...1.0, step: 0.05)
                        Text("\(Int(quality * 100)) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                TextField("File name prefix", text: $prefix)
                Text("Example: \(Settings.filenamePrefix) 2026-11-30 at 09.41.12.\(ImageFormat(rawValue: format)?.fileExtension ?? "png")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("History") {
                Stepper("Keep the last \(historyLimit) captures", value: $historyLimit, in: 10...500, step: 10)
                Button("Clear History", role: .destructive) { HistoryStore.shared.clear() }
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = folder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            Settings.saveDirectory = url
            folder = Settings.saveDirectory
        }
    }
}

private struct ShortcutSettings: View {
    @ObservedObject private var hotKeys = HotKeyManager.shared
    @State private var version = 0
    @State private var macOSShortcutsOn = SystemScreenshotShortcuts.anyEnabled

    var body: some View {
        Form {
            Section {
                ForEach(CaptureAction.allCases) { action in
                    HStack {
                        Label(action.title, systemImage: action.symbolName)
                        Spacer()
                        if let name = hotKeys.systemConflicts[action] {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("macOS uses this for “\(name)”, so Blink doesn't. Pick another combination or turn off the macOS screenshot shortcuts below.")
                        } else if hotKeys.failedActions.contains(action) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .help("Already used by another app — pick a different combination.")
                        }
                        ShortcutRecorderView(
                            action: action,
                            shortcut: ShortcutStore.shared.shortcut(for: action),
                            hasConflict: hotKeys.failedActions.contains(action)
                        ) { newValue in
                            ShortcutStore.shared.set(newValue, for: action)
                            version += 1
                        }
                        .frame(width: 150, height: 24)
                        .id("\(action.rawValue)-\(version)")
                    }
                }
            } footer: {
                Text("Click a field and press the new combination. ⌫ removes a shortcut, Esc cancels.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("macOS screenshot shortcuts")
                        Text(macOSShortcutsOn
                             ? "⇧⌘3, ⇧⌘4 and ⇧⌘5 open macOS's own screenshot tool. Blink never uses a combination macOS is using, so turn these off if you want them for Blink."
                             : "Off — ⇧⌘3, ⇧⌘4 and ⇧⌘5 are free for Blink.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if macOSShortcutsOn {
                        Button("Turn Off") {
                            SystemScreenshotShortcuts.disableAll()
                            macOSShortcutsOn = SystemScreenshotShortcuts.anyEnabled
                            HotKeyManager.shared.registerAll()
                        }
                    } else {
                        Button("Keyboard Settings…") { SystemScreenshotShortcuts.openKeyboardShortcutsSettings() }
                    }
                }
            }

            Section {
                Button("Reset to Defaults") {
                    ShortcutStore.shared.resetToDefaults()
                    version += 1
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            macOSShortcutsOn = SystemScreenshotShortcuts.anyEnabled
            HotKeyManager.shared.registerAll()
        }
    }
}

private struct RecordingSettings: View {
    @AppStorage(SettingsKey.recordShowClicks) private var showClicks = true
    @AppStorage(SettingsKey.recordSystemAudio) private var systemAudio = false
    @AppStorage(SettingsKey.recordMicrophone) private var microphone = false
    @AppStorage(SettingsKey.timeLapseInterval) private var interval = 5.0

    var body: some View {
        Form {
            Section("Screen recording") {
                Toggle("Highlight mouse clicks", isOn: $showClicks)
                Toggle("Record system audio", isOn: $systemAudio)
                Toggle("Record microphone", isOn: $microphone)
                Text("Start a recording with the Record shortcut, drag an area (or click for the whole screen). Press the shortcut again or click the red menu bar icon to stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Time-lapse") {
                Picker("Take a frame every", selection: $interval) {
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                    Text("5 seconds").tag(5.0)
                    Text("10 seconds").tag(10.0)
                    Text("30 seconds").tag(30.0)
                    Text("1 minute").tag(60.0)
                }
                Text("Frames are assembled into a 10 fps video of the display the pointer is on.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutSettings: View {
    @State private var hasPermission = Permissions.hasScreenRecording

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    BlinkBadge(size: 46)
                    VStack(alignment: .leading) {
                        Text("Blink").font(.title2.bold())
                        Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates…") { Updater.shared.check(userInitiated: true) }
                }
            }
            Section("Permissions") {
                HStack {
                    Label("Screen Recording", systemImage: hasPermission ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(hasPermission ? .green : .red)
                    Spacer()
                    Button("Open System Settings") {
                        Permissions.requestScreenRecording()
                        Permissions.openScreenRecordingSettings()
                    }
                    if !hasPermission {
                        Button("Relaunch Blink") { Permissions.relaunch() }
                    }
                }
            }
            Section("Troubleshooting") {
                Button("Open Log File") { NSWorkspace.shared.open(Logger.shared.logURL) }
                Button("Show Crash Reports") {
                    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
                    NSWorkspace.shared.open(url)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { hasPermission = Permissions.hasScreenRecording }
    }
}
