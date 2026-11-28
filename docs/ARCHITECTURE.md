# DroidSync — System Architecture & Technical Blueprint

This document defines the software architecture, concurrency model, subprocess execution pipeline, and state management for **DroidSync**.

---

## 1. High-Level Architecture

DroidSync is built as a pure native macOS desktop application using **SwiftUI** and **AppKit** under **Swift 6**. It uses a layered, unidirectional data-flow architecture:

```mermaid
flowchart LR
    subgraph UI ["1. Presentation Layer"]
        MainView["MainView"]
        Sidebar["SidebarView"]
        Views["Feature Views"]
    end

    subgraph State ["2. State Layer (@MainActor)"]
        AppState["AppState"]
    end

    subgraph Services ["3. Service Layer"]
        ADBManager["ADBManager"]
        TransferManager["TransferManager"]
        PreviewManager["PreviewManager"]
    end

    subgraph System ["4. Subprocess Layer"]
        ADB["adb subprocess"]
        Pipes["Unix Pipes"]
    end

    UI -->|User Actions| State
    State -->|Calls Async Methods| Services
    Services -->|Spawns / Streams| System
    System -->|Output Streams| Services
    Services -->|State Mutation| State
    State -->|@Published Updates| UI
```

---

## 2. Presentation & Application Lifecycle Layer

### 2.1 Entry Point & AppKit Integration (`DroidSync.swift`)
- **`DroidSyncApp`**: Conforms to SwiftUI's `App` protocol. Sets activation policy to `.regular` and binds the custom `AppDelegate`.
- **`AppDelegate`**: Implements native macOS window lifecycle behaviors:
  - `applicationShouldTerminateAfterLastWindowClosed`: Returns `true` to ensure the app quits cleanly when the primary window is closed.
  - `applicationShouldHandleReopen`: Reopens or brings the window to the front when the macOS Dock icon is clicked.
  - **Window Titlebar Double-Click**: Installs a local `NSEvent` monitor for double-clicks on the window's title/header area (height: 56pt). Verifies the click was not on an `NSControl` and triggers `window.performZoom(nil)` to match macOS native zoom behaviors.
- **Custom About Panel**: Built via `NSAlert` with standard typography, copyright notices, and the custom application icon.

### 2.2 View Hierarchy (`Views/`)
The user interface follows a modern `NavigationSplitView` architecture:
- **`MainView`**: The root container. Houses the `NavigationSplitView` and docks the `TransferQueueBar` at the bottom of the detail column.
- **`SidebarView`**: Navigation list displaying:
  - Device connection status card (device name, model, connection type, battery indicator).
  - Primary navigation items (`Overview`, `All Files`, `Photos & DCIM`, `Downloads`, `Music`, `Installed Apps`, `Storage Lens`, `Wireless Pairing`).
  - Storage volume selector (Internal Storage vs. SD/OTG storage).
- **Section Detail Views**:
  - `DashboardView`: Real-time hardware gauges, battery temperature, storage breakdown, quick controls, and 1-click backup.
  - `FileBrowserView`: Dual-mode (List/Grid) file browser with breadcrumbs, in-place renaming, clipboard actions, and Quick Look.
  - `PhotoGalleryView`: Apple Photos-inspired media gallery with thumbnail zoom and batch export.
  - `AppManagerView`: App management with category filters (User, System, All, Frozen) and drag-and-drop installer.
  - `StorageLensView`: Disk usage tree and space-waster scanner (>25MB, >50MB, >100MB, >500MB).
  - `WirelessPairView`: Pairing assistant for Android 11+ Wireless Debugging.
  - `TransferQueueBar`: Slide-up HUD displaying real-time transfer progress, speed (MB/s), and active transfer tasks.

---

## 3. Reactive State Management (`App/AppState.swift`)

The entire application state is centralized in `AppState`, isolated to `@MainActor`:

```mermaid
classDiagram
    class AppState {
        +connectedDevices: [Device]
        +selectedDevice: Device?
        +currentSection: NavigationSection
        +currentPath: String
        +filesInCurrentDirectory: [DeviceFile]
        +selectedFileIDs: Set~String~
        +isLoadingFiles: Bool
        +searchText: String
        +refreshDevices()
        +loadFiles(path: String)
        +toggleSelectAll()
        +copySelectedFiles()
        +pasteFiles()
    }
```

### Key Responsibilities of `AppState`:
1. **Device Discovery & Selection**: Maintains list of connected devices; auto-selects primary device upon connection.
2. **Navigation Routing**: Drives active view via `currentSection` enum (`.dashboard`, `.files(path:)`, `.photos`, `.apps`, etc.).
3. **File Browser State**:
   - Manages directory browsing (`currentPath`), directory listings, selection sets (`selectedFileIDs`), and search query filtering.
   - Computes multi-selection summaries (e.g., total selected bytes via `formattedSelectedSize`).
4. **On-Device Clipboard**: Manages copy/cut state (`clipboardFiles`, `isCutOperation`) for direct on-device file manipulation without routing data through Mac RAM.

---

## 4. Service & Subprocess Layer (`Services/`)

DroidSync delegates all device interactions to dedicated singleton services designed for asynchronous execution.

### 4.1 `ADBManager` (`Services/ADBManager.swift`)
The core communication engine between macOS and the Android Debug Bridge.
- **Path Auto-Discovery**: Automatically locates the `adb` executable in standard locations (`~/Library/Android/sdk/platform-tools/adb`, `/opt/homebrew/bin/adb`, `/usr/local/bin/adb`, `/usr/bin/adb`) and caches the verified path.
- **Deadlock-Free Subprocess Execution**: Spawns macOS `Process` instances and concurrently consumes `stdout` and `stderr` using dedicated dispatch queues or async readers, completely avoiding the 64KB Unix pipe buffer deadlock.
- **`ActiveProcessHolder`**: Thread-safe holder (`@unchecked Sendable` with `NSLock`) that tracks the currently running transfer or long-running command, enabling clean cancellation upon user request.
- **High-Speed Streaming**:
  - `exec-out screencap -p`: Directly streams raw PNG screenshot bytes into memory in under 300ms without writing to device storage.
  - `screenrecord`: Orchestrates non-blocking screen recordings and preserves MP4 headers upon graceful SIGINT/termination.
  - Split APK Installation: Unpacks multi-part `.xapk` / `.apks` archives and coordinates `adb install-multiple`.

### 4.2 `TransferManager` (`Services/TransferManager.swift`)
A robust asynchronous transfer queue engine isolated to `@MainActor`:
- **FIFO Task Queue**: Queues downloads and uploads (`TransferTask`), processing items sequentially or in controlled parallel tasks.
- **Accurate Rate & ETA Calculation**: Tracks byte deltas over rolling time windows to compute transfer speed (MB/s) and estimated time remaining (ETA).
- **Background Execution**: Runs ADB pull/push operations in detached async Tasks so UI rendering remains locked at 60/120 fps.
- **Notification Dispatch**: Posts `.transferDidComplete` notifications upon task finish to trigger automatic directory refreshes.

### 4.3 `PreviewManager` (`Services/PreviewManager.swift`)
Manages native macOS **Quick Look** previews:
- **Temporary Cache Store**: Maintains an isolated temporary folder (`NSTemporaryDirectory()/DroidSyncPreviews/`).
- **On-Demand Pull**: When the user presses `Spacebar` on any file in the browser or gallery, `PreviewManager` pulls the target file to the cache directory and triggers macOS Quick Look UI.
- **Auto Cleanup**: Disposes of preview references when the preview panel is dismissed.

---

## 5. Swift 6 Concurrency & Memory Safety

DroidSync is engineered to comply with **Swift 6 Strict Concurrency** (`-strict-concurrency=complete`):

1. **`Sendable` Compliance**: All data transfer objects (`Device`, `DeviceFile`, `StorageVolume`, `AppInfo`, `TransferTask`, `FileTransferProgress`) conform to `Sendable`.
2. **Actor Boundaries**:
   - `AppState`, `TransferManager`, and `PreviewManager` are isolated to `@MainActor`.
   - Subprocess I/O tasks run on cooperative background worker threads via `Task.detached` or `withCheckedThrowingContinuation`.
3. **No Force Unwrapping**: Production code avoids force unwrapping (`!`), opting for `guard let`, `if let`, and throwing typed error structures.

---

## 6. Data & Domain Models (`Models/`)

| Model | Purpose | Sendable |
| :--- | :--- | :---: |
| **`Device`** | Represents an Android device (serial, model, manufacturer, state, battery info, Wi-Fi status). | Yes |
| **`DeviceFile`** | Represents a file or directory on the device (name, path, size, modification date, permissions, file type). | Yes |
| **`StorageVolume`** | Internal vs. SD Card / USB OTG volume details (mount path, label, total/free space). | Yes |
| **`AppInfo`** | Installed Android package metadata (package name, label, version, user/system flag, enabled state). | Yes |
| **`TransferTask`** | State and metrics for an active or completed file transfer (direction, progress, speed, status). | Yes |
| **`StorageModels`** | Hierarchical disk usage node for Storage Lens tree representations. | Yes |
| **`MediaModels`** | Categorized media item representations for the Photo Gallery (DCIM, Screenshots, Videos). | Yes |

---

## 7. Copyright & Attribution

Copyright © 2026 **Kyaw Moe Oo**. All rights reserved.  
Licensed under the Apache License, Version 2.0.
