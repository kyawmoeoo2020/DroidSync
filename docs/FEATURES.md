# DroidSync — Feature Catalog & Technical Specifications

This document provides a comprehensive catalog of all features in **DroidSync**, detailing the user experience (UX), keyboard shortcuts, design behaviors, and underlying ADB/system mechanisms.

---

## 1. Real-Time Dashboard & Hardware Diagnostics

The **Overview / Dashboard** gives users a complete hardware summary of the connected Android device upon launching the app.

* **Live Battery Health Gauge**:
  - Displays battery percentage, charging state (AC, USB, Wireless), and live battery temperature in Celsius (°C).
  - *Mechanism*: Reads `dumpsys battery` via `ADBManager` and parses key-value telemetry pairs.
* **Storage Overview Meter**:
  - Visual circular/bar progress meter displaying used vs. free internal storage.
  - *Mechanism*: Parses output of `df /sdcard` or `statvfs`.
* **Hardware & OS Identification**:
  - Displays manufacturer, commercial model name, Android OS version (e.g., Android 14 / API 34), and serial number.
  - *Mechanism*: Queries `getprop ro.product.manufacturer`, `getprop ro.product.model`, and `getprop ro.build.version.release`.
* **🖥️ 1-Click Screen Mirroring (`scrcpy`)**:
  - Allows full remote control of the phone with low-latency (60fps), Mac mouse navigation, and Mac keyboard typing.
  - *Mechanism*: Auto-locates `scrcpy` binary on macOS (`/opt/homebrew/bin/scrcpy` or `/usr/local/bin/scrcpy`) and launches it as an isolated subprocess targeting the device serial.

---

## 2. Finder-Grade File Browser

The **All Files** section provides a full-featured macOS Finder alternative for Android filesystems.

```mermaid
flowchart TD
    A[File Browser View] --> B[Dual Layout Switcher]
    B --> B1[List View with Columns]
    B --> B2[Grid View with Dynamic Icon Sizing]
    
    A --> C[Storage Volume Selector]
    C --> C1[Internal Storage: /sdcard]
    C --> C2[External SD / OTG: /storage/XXXX-XXXX]

    A --> D[File Operations]
    D --> D1["On-Device Clipboard (⌘C, ⌘X, ⌘V)"]
    D --> D2["In-Place Rename (Right-Click ➔ Rename)"]
    D --> D3["Quick Look Preview (Spacebar)"]
    D --> D4["Drag & Drop to/from macOS Finder"]
    D --> D5["Deep Recursive Search"]
```

### Key Capabilities:
* **Dual Layout Modes**:
  - **List View**: Displays Name, Size, Type, Date Modified, and POSIX permissions in column headers.
  - **Grid View**: Finder-style icon grid with scalable icons and item titles.
* **Storage Volume Switcher**:
  - Automatically identifies internal storage (`/sdcard` or `/storage/emulated/0`) and external MicroSD cards or USB OTG drives (`/storage/XXXX-XXXX`).
  - Displays live free space indicators for each storage volume.
* **On-Device File Clipboard (`⌘C`, `⌘X`, `⌘V`)**:
  - Copies or cuts files and directories directly on the device using native `cp -r` or `mv` commands via ADB shell, transferring zero data over the Mac USB/RAM bus.
* **In-Place Renaming**:
  - Right-click any file or folder ➔ select **Rename...** to edit the filename in-place.
* **Deep Device Search**:
  - Instant live filtering in the current folder, or deep recursive device search using `find`.
* **Two-Way Drag & Drop**:
  - Drag files from macOS Finder into the browser window to upload.
  - Drag files out of the browser window to macOS desktop/Finder to download.
* **Quick Look Preview (`Spacebar`)**:
  - Highlight any media file or document and hit `Spacebar` to immediately preview it via native macOS Quick Look.

---

## 3. 1-Click Smart Phone Backup to Mac

Located directly on the Dashboard, the **Smart Backup Assistant** allows users to back up critical mobile data to their Mac in a single click.

* **Backup Presets**:
  - Users can select any combination of preset folders:
    1. **Camera Photos & Videos (`/sdcard/DCIM`)**
    2. **Pictures & Screenshots (`/sdcard/Pictures`)**
    3. **Downloads (`/sdcard/Download`)**
    4. **Documents (`/sdcard/Documents`)**
    5. **Music (`/sdcard/Music`)**
    6. **Movies (`/sdcard/Movies`)**
* **Destination**:
  - Automatically structures backups into timestamped packages:  
    `~/Backups/DroidSync/<Device_Model>_<Timestamp>/`
* **Real-Time Progress**:
  - Streams aggregate progress, bytes copied, and speed to the `TransferQueueBar`.

---

## 4. Dedicated Camera & Photos Media Gallery

The **Photos & DCIM** section delivers an Apple Photos-like browsing experience for Android photo libraries.

* **Smart Media Filtering**:
  - Automatically filters and sorts media into category tabs: **Camera (DCIM)**, **Pictures**, **Screenshots**, and **Videos**.
* **Thumbnail Zoom Slider**:
  - Slider control allowing users to scale thumbnail sizes fluidly from compact contact-sheet view to high-resolution previews.
* **1-Click Batch Export**:
  - Multi-select photos (Shift-click, ⌘-click, or Select All) and export directly into macOS `~/Pictures` or a custom user directory.
* **Full-Resolution Spacebar Preview**:
  - Native macOS Quick Look preview for photos, videos, and documents. A temporary copy is downloaded first with visible progress and a Cancel button.

---

## 5. High-Speed Screenshots & Screen Recording

* **Sub-Second Screenshot Streaming**:
  - *Mechanism*: Streams binary image data using `exec-out screencap -p`, bypassing the file system completely.
  - Screenshot finishes in under 300ms.
  - **Copy to Clipboard**: Instantly copies the PNG image to the macOS system pasteboard (`NSPasteboard.general`) for immediate pasting (`⌘V`) into Slack, Figma, Notes, etc.
  - **Save Image**: Writes the file to disk and automatically reveals it in Finder.
* **1-Click Screen Recording**:
  - Records the Android screen to MP4 via `screenrecord`.
  - Features an active recording timer in the UI.
  - Cleanly signals the recording process to finalize MP4 file index headers before pulling the file to Mac.

---

## 6. App Manager & Next-Gen App Bundle Installer

The **Installed Apps** view allows managing applications and installing Android packages.

* **Categorized App Views**:
  - **User Apps**: 3rd-party apps downloaded from Google Play or sideloaded.
  - **System Apps**: Pre-installed vendor apps.
  - **All Apps**: Complete system manifest listing.
  - **Frozen / Disabled Apps**: Apps that have been disabled via ADB.
* **Universal App Package Installer**:
  - Accepts standard `.apk` files as well as modern split app packages: `.xapk`, `.apks`, `.apkm`, and `.zip`.
  - Automatically extracts split APK bundles into temporary directories and coordinates `adb install-multiple -r`.
* **Human-Readable Error Translation**:
  - Translates cryptic Android install error codes into clear messages:
    - `INSTALL_FAILED_ALREADY_EXISTS`: App exists with different signature.
    - `INSTALL_FAILED_VERSION_DOWNGRADE`: Target version is older than installed version.
    - `INSTALL_FAILED_NO_MATCHING_ABIS`: Incompatible CPU architecture (e.g. ARM64 vs. x86).
* **Batch APK Export**:
  - Select one or more installed apps and export their `.apk` installers to Mac.
* **App Controls**:
  - Launch app on phone, Force Stop (`am force-stop`), Clear Data/Cache (`pm clear`), or Freeze/Disable bloatware (`pm disable-user`).

---

## 7. Power & Hardware Quick Controls

Provides instant Mac-to-Android hardware controls:
* **Reboot Shortcuts**: 1-click reboot to **Normal**, **Recovery**, or **Bootloader / Fastboot** mode.
* **Screen Lock / Wake**: Simulates `KEYCODE_POWER` (keyevent 26) to toggle screen power.
* **Volume Controls**: Send `KEYCODE_VOLUME_UP`, `KEYCODE_VOLUME_DOWN`, or `KEYCODE_VOLUME_MUTE` directly from macOS.

---

## 8. Mac ➔ Phone Clipboard Sharing

* **Push Text to Phone**:
  - Reads text from the macOS clipboard or a custom input field and sends keystrokes into whatever text input field is currently active on Android using `input text`.
  - Automatically sanitizes spaces and special characters for terminal safety.

---

## 9. Storage Lens (Disk Space Analyzer)

The **Storage Lens** section inspects Android storage health and identifies disk space hogs.

* **Directory Breakdown**:
  - Interactive visual tree analyzing size breakdown by top-level directories (`/sdcard/Android`, `/sdcard/DCIM`, `/sdcard/Download`, etc.).
* **Space Wasters Finder**:
  - Instant filter to scan the device for large files exceeding **25MB**, **50MB**, **100MB**, or **500MB**.
  - One-click actions to Quick Look preview, download to Mac, or delete to reclaim storage.

---

## 10. Wireless ADB Pairing (Wi-Fi Mode)

The **Wireless Pairing** section eliminates USB cable requirements for Android 11+ devices.

* **Pairing Assistant**:
  - Step-by-step guidance for enabling **Wireless Debugging** in Android Developer Options.
  - Input fields for IP Address, Pairing Port, and 6-digit Wi-Fi Pairing Code (`adb pair <ip>:<port> <code>`).
* **Connection Manager**:
  - Connects to paired devices (`adb connect <ip>:<port>`).
  - Remembers your last IP address and connect port across sessions, with Connect and Disconnect buttons.

---

## Copyright & Attribution

Copyright © 2026 **Kyaw Moe Oo**. All rights reserved.  
Licensed under the Apache License, Version 2.0.
