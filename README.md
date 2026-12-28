<p align="center">
  <img src="Resources/BlinkLogo.png" width="96" alt="Blink logo">
</p>

<h1 align="center">Blink</h1>

<p align="center">
  <b>Screenshots, annotations and screen recordings for macOS — one keystroke away.</b><br>
  Native, fast, private. No account, no cloud, no tracking.
</p>

<p align="center">
  <a href="https://github.com/jannikf/blink/releases/latest"><img src="https://img.shields.io/github/v/release/jannikf/blink?label=download&color=8b6cf6" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-555" alt="macOS 15+">
  <img src="https://img.shields.io/badge/notarized-Developer%20ID-2ea44f" alt="Signed and notarized">
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="The Blink capture bar floating over the desktop">
</p>

## Why Blink

- **Everything in one bar.** Click the menu bar icon and a glassy capture bar slides up: area, window, full screen, scrolling, text, recording and time-lapse, side by side.
- **Instant.** The screen freezes the moment you press a shortcut, so you capture exactly what you saw — menus, hovers and tooltips included.
- **Annotate in seconds.** Arrows, steps, highlights, blur and a pretty background, then ⌘↩ to copy and save in one go.
- **Long pages, too.** Scrolling capture stitches a whole web page or chat as you scroll.
- **Stays out of your way.** Lives in the menu bar, updates itself, and keeps everything on your Mac.

## Install

1. Download **Blink-x.y.z.dmg** from the [latest release](https://github.com/jannikf/blink/releases/latest).
2. Open it and drag **Blink** to **Applications**.
3. Open Blink and allow **Screen Recording** when macOS asks (System Settings → Privacy & Security).

Blink is signed with a Developer ID and notarized by Apple, so it opens without warnings. New versions install themselves — or choose **Check for Updates…** in the menu bar menu.

## Capture anything

| | Shortcut | |
|---|---|---|
| **Area** | ⇧⌘2 | Drag a rectangle on the frozen screen. A magnifier and size label help you hit the pixel. **Shift** for a square, **Space** to move, **Esc** to cancel. |
| **Window** | ⌥⇧⌘3 | Hover to highlight a window and click. Captured on its own, with or without its shadow. |
| **Full screen** | ⇧⌘1 | The display under the pointer. |
| **Scrolling** | ⇧⌘9 | Select the scrolling part of a window and scroll — Blink stitches the new rows with a live preview, and handles sticky headers and scrolling back up. |
| **Text (OCR)** | ⇧⌘7 | Select an area and the text lands on your clipboard. Danish, English and more, entirely on-device. |
| **Record** | ⇧⌘8 | Record an area or the whole display as HEVC `.mp4`, with click highlights, system audio and microphone. |
| **Time-lapse** | | One frame every 1 s to 10 min, assembled into a video. |
| **Self-timer** | | 3, 5 or 10 second countdown for menus that close when you press a key. |

Every shortcut can be changed in Settings → Shortcuts. Blink notices when macOS's own screenshot shortcuts clash and can turn them off for you.

## Annotate

<p align="center">
  <img src="docs/images/editor.png" alt="The Blink editor with arrows, numbered steps, a highlight and blur">
</p>

Crop, arrow, line, rectangle, ellipse, pen, highlighter, text, numbered steps, blur, pixelate, redact and spotlight — each with a single-key shortcut. Select, move and resize anything, change its colour later, duplicate it, and undo everything.

Turn on **Background** for a gradient frame, rounded corners and a soft shadow, ready for Slack, docs or a tweet:

<p align="center">
  <img src="docs/images/editor-export.png" width="640" alt="An exported screenshot with a gradient background">
</p>

## After the capture

- **Floating preview** — drag it straight into Slack or Mail, or copy, save, annotate or pin it. Hover for 3 seconds and it stays.
- **Pin to screen** — keep a screenshot floating above all windows while you work. Pinch or ⌘-scroll to zoom.
- **Recents** — every capture, one click away in the capture bar.

<p align="center">
  <img src="docs/images/recents.jpg" alt="The Recents panel in the capture bar">
</p>

## Make it yours

PNG, JPEG or HEIC; save folder and file names; clipboard, sound and preview behaviour; recording options — all in the capture bar's Settings panel.

<p align="center">
  <img src="docs/images/settings.jpg" alt="Blink settings in the capture bar">
</p>

---

## Building from source

Requires macOS 15 or later and a Swift 6 toolchain (Xcode or the Command Line Tools).

```bash
./build.sh            # builds Blink.app in the project folder
./build.sh install    # builds, copies to /Applications and restarts Blink
```

Local builds are marked as development builds, so the updater never replaces them on its own.

### Keeping the Screen Recording permission across rebuilds

macOS ties the Screen Recording permission to the app's code signature. An ad-hoc signed build
gets a new signature every time, so macOS quietly withdraws the permission after each rebuild.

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

### Releases

**Actions → Release → Run workflow**, enter a version (e.g. `2.2.0`). The workflow builds Blink,
signs it with the Developer ID certificate, notarizes it with Apple and publishes
`Blink-<version>.dmg` and `.zip` as a GitHub Release tagged `v<version>`. Installed copies pick
it up through the built-in updater. The secrets it needs are listed at the top of
`.github/workflows/release.yml`.

To build a release locally instead: `scripts/release.sh 2.2.0` (output in `dist/`). It needs Python 3.10
or later (`brew install python`).

To preview the installer window: `./build.sh && scripts/make-dmg.sh Blink .build/preview.dmg && open .build/preview.dmg`.

### Troubleshooting

- **Log:** `~/Library/Logs/Blink/blink.log` (Settings → About → Open Log File)
- **Crash reports:** `~/Library/Logs/DiagnosticReports/Blink-*.ips`
- Only run one copy of Blink at a time — two copies fight over the same shortcuts.

### Project structure

```
Sources/Blink/
├── main.swift, AppDelegate.swift   Entry point, menu bar item, app lifecycle
├── CaptureBar.swift                The floating capture bar, Recents and Settings panels
├── CaptureCoordinator.swift        Single entry point for every capture; countdown
├── ScreenCapture.swift             ScreenCaptureKit wrapper, permissions, multi-display geometry
├── SelectionWindow.swift           Area selection on the frozen screen, magnifier
├── WindowPicker.swift              Window hover/click selection
├── ScrollCapture.swift             Scrolling capture: frame stream, HUD, live preview
├── ScrollStitcher.swift            Overlap matching and stitching of scrolled frames
├── TextRecognizer.swift            OCR (Vision)
├── ScreenRecorder.swift            Video recording
├── TimeLapseManager.swift          Time-lapse
├── Output.swift                    Encoding, saving, clipboard, capture history
├── Preview.swift                   Floating previews, toasts, pinned screenshots
├── EditorModel.swift               Annotation model, undo, rendering, export
├── EditorCanvas.swift              Interactive editor canvas
├── EditorWindow.swift              Editor window and sidebar
├── SettingsWindow.swift            Settings panels
├── HotKeyManager.swift             Global shortcuts and macOS conflict detection
├── Updater.swift                   Self-updater (GitHub Releases, signature-checked)
└── …                               Theme, logo, settings storage, logging
scripts/release.sh                  Signed + notarized release build
scripts/make-dmg.sh                 Installer disk image (layout in dmg-settings.py)
scripts/make-dmg-background.swift   Regenerates the installer background
scripts/make-icon.swift             Regenerates the app icon from BlinkLogo.swift
```

To regenerate the artwork: `mkdir -p .build && swiftc Sources/Blink/BlinkLogo.swift scripts/make-icon.swift -o .build/make-icon && .build/make-icon`.
For the installer background, do the same with `make-dmg-background` in place of `make-icon`.
