# Blink

A macOS screenshot tool: area, window and full-screen captures, an annotation editor,
text recognition (OCR), screen recording, time-lapse and a capture history. Blink lives
in the menu bar and also has a regular window, which you open from the menu bar icon or the Dock.

## Features

| | |
|---|---|
| **Capture area** (⇧⌘2) | The screen freezes and you drag a rectangle. A magnifier and a size label help with precision. Hold **Shift** for a square, hold **Space** to move the selection, **Esc** cancels. Works on every connected display. |
| **Capture window** (⇧⌘3) | Hover to highlight a window, then click it. The window is captured on its own (overlapping windows are ignored), with or without its shadow. |
| **Capture full screen** (⇧⌘1) | Captures the display the pointer is on. |
| **Capture text / OCR** (⇧⌘7) | Select an area and the recognised text is copied to the clipboard (Danish, English and more). |
| **Record screen** (⇧⌘8) | Drag an area, or click to record the whole display. Stop it with the red menu bar button or by pressing the shortcut again. Saves an HEVC `.mp4`, with optional click highlights, system audio and microphone. |
| **Time-lapse** | Takes a frame every 1 s to 1 min and assembles them into a video. |
| **Self-timer** | 3, 5 or 10 second countdown, from the Blink window or the menu bar. |
| **Floating preview** | A thumbnail appears after each capture. Drag it straight into Slack, Mail and so on, or use its buttons to copy, save, show in Finder, annotate or pin. |
| **Annotation editor** | Arrow, line, rectangle, ellipse, pen, highlighter, text, numbered steps, pixelate, redact and crop. Includes colours, sizes, undo/redo, select & move, keyboard shortcuts for every tool (V A L R O P H T N X B C), Copy / Save / Save As / Share / Pin, and **Done** (⌘↩), which saves, copies and closes. |
| **Pin to screen** | Keeps a screenshot floating above all windows. Scroll to zoom, right-click for opacity, double-click or Esc to close. |
| **History** | Your recent captures in the Blink window. Double-click to annotate, drag out to share, right-click for more. |
| **Output options** | PNG, JPEG or HEIC; save folder; filename prefix; copy to clipboard; save to disk on/off; sound. Images are saved with correct Retina DPI, so they display at their real size. |
| **Shortcuts** | Every shortcut can be changed (Settings → Shortcuts). Blink warns you if a combination is already taken by macOS or another app. |

All shortcuts can be changed. macOS's own screenshot tool uses ⇧⌘3/4/5. If you want Blink to
take over those keys, turn them off under System Settings → Keyboard → Keyboard Shortcuts → Screenshots first.

## Requirements

- macOS 15 or later
- Swift 6 toolchain (Xcode or Command Line Tools)

## Building

```bash
./build.sh            # builds Blink.app in the project folder
./build.sh install    # builds, copies to /Applications and restarts Blink
```

### Keeping the Screen Recording permission across rebuilds

macOS ties the Screen Recording permission to the app's code signature. An ad-hoc signed
build gets a new signature every time, so macOS quietly withdraws the permission after each
rebuild. Captures then fail with "The user declined TCCs".

`build.sh` therefore signs with a stable identity, in this order:

1. `BLINK_SIGN_IDENTITY` (a name or SHA-1 hash from `security find-identity -v -p codesigning`)
2. a `Developer ID Application` certificate (the identity releases are signed with)
3. a certificate named `Blink Developer`
4. the first `Apple Development` certificate in your keychain (installed by Xcode)

Without any of these it signs ad-hoc and warns you. To create a `Blink Developer` certificate:
Keychain Access → Certificate Assistant → Create a Certificate…, Identity Type *Self Signed Root*,
Certificate Type **Code Signing**.

If captures still fail, open System Settings → Privacy & Security → Screen & System Audio
Recording, remove Blink with **–**, then add it again.

## Releases

Releases are built by GitHub Actions: **Actions → Release → Run workflow**, enter a version
(e.g. `2.1.0`). The workflow builds Blink, signs it with the Developer ID certificate,
notarizes it with Apple and publishes `Blink-<version>.dmg` and `.zip` as a GitHub Release
tagged `v<version>`. The secrets it needs are listed at the top of
`.github/workflows/release.yml`.

To build a release locally instead: `scripts/release.sh 2.1.0` (output in `dist/`). See the
comment at the top of the script for the notarization credentials.

## Troubleshooting

- **Log:** `~/Library/Logs/Blink/blink.log` (Settings → About → Open Log File)
- **Crash reports:** `~/Library/Logs/DiagnosticReports/Blink-*.ips`. Blink no longer intercepts
  crash signals, so macOS writes a full report with a stack trace whenever it crashes.
- Only run one copy of Blink at a time. Two copies fight over the same global shortcuts.

## Project structure

```
Sources/Blink/
├── main.swift               Entry point
├── AppDelegate.swift        Menu bar item, main menu, app lifecycle
├── CaptureCoordinator.swift Single entry point for every capture; countdown HUD
├── ScreenCapture.swift      ScreenCaptureKit wrapper, permissions, multi-display geometry
├── SelectionWindow.swift    Overlay panels + area selection (frozen screen, magnifier)
├── WindowPicker.swift       Window hover/click selection
├── Output.swift             Encoding, saving, clipboard, sounds, capture history
├── Preview.swift            Floating thumbnails, toasts, pinned screenshots
├── EditorModel.swift        Annotation model, undo, renderer, export
├── EditorCanvas.swift       Interactive editor canvas
├── EditorWindow.swift       Editor window and toolbar (SwiftUI)
├── MainWindow.swift         Blink window: capture buttons and history (SwiftUI)
├── SettingsWindow.swift     Settings (SwiftUI)
├── HotKeyManager.swift      Global shortcuts (Carbon), shortcut model & storage
├── ShortcutRecorder.swift   Shortcut recording control
├── ScreenRecorder.swift     Video recording (SCRecordingOutput)
├── TimeLapseManager.swift   Time-lapse (AVAssetWriter)
├── TextRecognizer.swift     OCR (Vision)
├── Settings.swift           Preferences
└── Logger.swift             File logging
scripts/make-icon.swift      Regenerates the Dock icon and logo PNG from BlinkLogo.swift
```

To regenerate the artwork, run `mkdir -p .build && swiftc Sources/Blink/BlinkLogo.swift scripts/make-icon.swift -o .build/make-icon && .build/make-icon`.
