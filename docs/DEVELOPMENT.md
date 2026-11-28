# DroidSync — Developer Handbook & Build Guide

This guide covers local environment setup, building from source, testing, and generating production release bundles for **DroidSync**.

---

## 1. System Requirements & Prerequisites

* **macOS Version**: macOS 14.0 (Sonoma) or macOS 15.0 (Sequoia) or later.
* **Apple Toolchain**: Xcode 15.0+ or Command Line Tools with **Swift 6.0** support.
* **Android Debug Bridge**: Android SDK Platform-Tools (`adb`) installed on PATH or standard directories:
  ```bash
  # Install via Homebrew
  brew install android-platform-tools

  # (Optional) Install scrcpy for 60fps screen mirroring
  brew install scrcpy

  # (Optional) Install create-dmg for styled installer generation
  brew install create-dmg
  ```

---

## 2. Repository Structure

```text
DroidSync/
├── Package.swift               # Swift Package Manager manifest (Swift 6.0)
├── Info.plist                  # macOS Application bundle metadata
├── AGENTS.md                   # AI Agent & Developer Constitution
├── LICENSE                     # Apache 2.0 License
├── NOTICE                      # Copyright & Attribution Notice
├── README.md                   # Project Overview & Quick Start
├── bundle.sh                   # Release .app bundler & code-signing script
├── build-dmg.sh                # Release .dmg installer packaging script
├── Resources/                  # Static assets (AppIcon.icns, logos, DMG artwork)
├── docs/                       # Technical documentation suite
│   ├── README.md               # Documentation Index
│   ├── ARCHITECTURE.md         # System Architecture & Technical Blueprint
│   ├── FEATURES.md             # Feature Specifications & ADB Command Mapping
│   └── DEVELOPMENT.md          # Developer Handbook & Build Guide
└── Sources/
    └── DroidSync/
        ├── DroidSync.swift     # App entry point & AppKit AppDelegate
        ├── App/
        │   └── AppState.swift  # Central reactive state (@MainActor)
        ├── Models/             # Domain & transfer data structures
        ├── Views/              # SwiftUI views & custom AppKit controls
        └── Services/           # Asynchronous ADB, Transfer, & Preview managers
```

---

## 3. Building & Running Locally

### 3.1 Debug Build
Compile the debug binary with Swift Package Manager:
```bash
swift build
```

### 3.2 Running the Application
Launch DroidSync directly from the command line:
```bash
swift run DroidSync
```

### 3.3 Running Automated Tests
Execute the automated test suite (parser, quoting, transfer-math, and storage tests):
```bash
swift test
```
The suite lives in `Tests/DroidSyncTests` and runs automatically in GitHub Actions (`.github/workflows/ci.yml`).

---

## 4. Release Packaging & Distribution

DroidSync provides automated shell scripts to build production-ready `.app` bundles and `.dmg` installers:

### 4.1 Step 1: Package the macOS App Bundle (`./bundle.sh`)
Builds **universal** binaries (arm64 + x86_64), creates the macOS bundle structure (`DroidSync.app`), copies `Info.plist`, injects application icons, and signs the bundle. Without `CODESIGN_IDENTITY` it uses an ad-hoc signature for local use:
```bash
./bundle.sh
```
For distribution, sign with a Developer ID so Gatekeeper accepts the app:
```bash
export CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
./bundle.sh
```
*Output Location*: `build/DroidSync.app`

### 4.2 Step 2: Generate the Styled DMG Installer (`./build-dmg.sh`)
Generates a drag-and-drop installer disk image with custom background styling, custom volume icons, and an Applications symlink. If `NOTARY_PROFILE` is set, the DMG is also notarized and stapled:
```bash
export NOTARY_PROFILE="droidsync-notary"
./build-dmg.sh
```
Create the profile once with:
```bash
xcrun notarytool store-credentials "droidsync-notary" \
  --apple-id "you@example.com" --team-id "TEAMID" --password "app-specific-password"
```
*Output Location*: `build/DroidSync.dmg`

---

## 5. Engineering Standards & Concurrency Directives

All contributions and AI-generated code must adhere strictly to the following directives:

1. **Swift 6 Strict Concurrency**:
   - Every file must compile cleanly under Swift 6 strict concurrency with **0 warnings and 0 errors**.
   - Use `Sendable` structs for models passed across actor boundaries.
   - UI mutations must be isolated to `@MainActor`.
2. **Subprocess Pipe Deadlock Prevention**:
   - Never synchronously read `stdout` followed by `stderr` sequentially on subprocesses.
   - Always consume both streams concurrently using dispatch queues or async streams to prevent deadlocks on outputs exceeding 64KB.
3. **AppKit & macOS HIG Compliance**:
   - Double-clicking empty areas of the window title/header bar must trigger `performZoom:`.
   - Closing the window must terminate the application (`applicationShouldTerminateAfterLastWindowClosed = true`).
   - Clicking the Dock icon must restore the key window (`applicationShouldHandleReopen = true`).
   - Resizable splitters must use appropriate `NSCursor` push/pop states.
4. **Attribution & Licensing Integrity**:
   - All source files, about panels, and documentation must preserve:  
     `Copyright © 2026 Kyaw Moe Oo. All rights reserved.`
   - Preserve Apache License 2.0 and NOTICE files intact.

---

## 6. Troubleshooting Common Issues

| Issue | Cause | Resolution |
| :--- | :--- | :--- |
| `adb: command not found` | Android SDK Platform-Tools not in PATH | Install via `brew install android-platform-tools` or set PATH in `~/.zshrc`. |
| Device status is `unauthorized` | Phone hasn't accepted RSA fingerprint | Check phone screen and tap "Always allow from this computer". |
| App closes immediately when run | Window closed or activation policy mismatch | Verify `AppDelegate` window lifecycle and `activationPolicy = .regular`. |
| `create-dmg` fails | Tool not installed | The script automatically falls back to `hdiutil` if `create-dmg` is absent. |

---

## Copyright & Attribution

Copyright © 2026 **Kyaw Moe Oo**. All rights reserved.  
Licensed under the Apache License, Version 2.0.
