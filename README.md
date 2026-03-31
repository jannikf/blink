# Blink

A macOS menubar screenshot application with full screen, area selection, and window capture modes.

## Features

- **Menubar icon** with dropdown menu
- **Three capture modes:**
  - Full screen capture (⌘⇧1)
  - Area selection (⌘⇧2) - click and drag
  - Window capture (⌘⇧3) - click on a window
- **Output:** Saves PNG to Desktop + copies to clipboard
- **Global keyboard shortcuts**

## Building

### Prerequisites

- macOS 12.0 or later
- Swift 5.7+ (included with Xcode or Command Line Tools)

### Build

```bash
./build.sh
```

Or manually:

```bash
swiftc -o Blink \
    -framework Cocoa \
    -framework Carbon \
    -framework CoreGraphics \
    Sources/Blink/*.swift
```

### Troubleshooting Build Errors

If you see "redefinition of module 'SwiftBridging'" errors, your Command Line Tools have a known bug. Fix with:

```bash
sudo mv /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap \
        /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap.bak
```

Or reinstall Command Line Tools:
```bash
sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install
```

## Running

```bash
./Blink
```

The app runs in the menubar. Click the camera icon to access capture options.

## Permissions

The app requires:

1. **Screen Recording** - for capturing screenshots
   - System Preferences > Privacy & Security > Screen Recording

2. **Accessibility** - for global keyboard shortcuts (optional)
   - System Preferences > Privacy & Security > Accessibility

## Keyboard Shortcuts

| Shortcut | Action |
|----------|--------|
| ⌘⇧1 | Capture full screen |
| ⌘⇧2 | Capture area (drag to select) |
| ⌘⇧3 | Capture window (click to select) |

Press **Escape** to cancel area or window selection.

## Project Structure

```
blink/
├── Package.swift              # Swift Package Manager manifest
├── build.sh                   # Build script
├── Sources/
│   └── Blink/
│       ├── main.swift         # App entry point
│       ├── AppDelegate.swift  # Menubar setup
│       ├── ScreenCapture.swift    # Screenshot logic
│       ├── SelectionWindow.swift  # Area selection UI
│       ├── WindowPicker.swift     # Window selection UI
│       └── HotKeyManager.swift    # Global shortcuts
└── Resources/
    └── Info.plist             # App metadata
```
