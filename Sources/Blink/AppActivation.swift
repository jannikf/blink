import Cocoa
import SwiftUI
import UniformTypeIdentifiers

/// Switches between a pure menu-bar app and a regular app (Dock icon, menu bar, ⌘-Tab)
/// depending on whether any of our windows are open.
@MainActor
enum AppActivation {
    static func windowWillShow() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate()
    }

    static func windowDidClose() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let anyVisible = NSApp.windows.contains {
                $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled)
            }
            if !anyVisible { NSApp.setActivationPolicy(.accessory) }
        }
    }
}
