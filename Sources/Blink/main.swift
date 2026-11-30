import Cocoa

Logger.shared.installExceptionLogging()
Settings.registerDefaults()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }   // NSApplication.delegate is weak
}
