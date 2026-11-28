import Foundation
import SwiftUI
import Combine
import AppKit

public enum NavigationSection: Hashable, Sendable {
    case dashboard
    case files(path: String)
    case photos
    case downloads
    case music
    case apps
    case storageLens
    case wirelessPair

    public var title: String {
        switch self {
        case .dashboard: return "Overview"
        case .files: return "All Files"
        case .photos: return "Photos & DCIM"
        case .downloads: return "Downloads"
        case .music: return "Music"
        case .apps: return "Installed Apps"
        case .storageLens: return "Storage Lens"
        case .wirelessPair: return "Wireless Pairing"
        }
    }

    public var systemImage: String {
        switch self {
        case .dashboard: return "gauge.with.dots.needle.bottom.50percent"
        case .files: return "folder.fill"
        case .photos: return "photo.on.rectangle.angled"
        case .downloads: return "arrow.down.circle.fill"
        case .music: return "music.note.list"
        case .apps: return "square.grid.2x2.fill"
        case .storageLens: return "chart.pie.fill"
        case .wirelessPair: return "wifi.circle.fill"
        }
    }

    @MainActor
    public static let primarySections: [NavigationSection] = [
        .dashboard,
        .files(path: "/sdcard"),
        .photos,
        .downloads,
        .music,
        .apps,
        .storageLens,
        .wirelessPair
    ]
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var connectedDevices: [Device] = []
    @Published public var selectedDevice: Device?
    @Published public var currentSection: NavigationSection = .dashboard

    // File Browser state
    @Published public var currentPath: String = "/sdcard"
    @Published public var filesInCurrentDirectory: [DeviceFile] = []
    @Published public var selectedFileIDs: Set<String> = []
    @Published public var lastSelectedFileID: String? = nil
    @Published public var isLoadingFiles: Bool = false
    @Published public var searchText: String = ""

    public var selectedFile: DeviceFile? {
        get {
            guard let id = selectedFileIDs.first else { return nil }
            return filesInCurrentDirectory.first { $0.id == id }
        }
        set {
            if let file = newValue {
                selectedFileIDs = [file.id]
                lastSelectedFileID = file.id
            } else {
                selectedFileIDs.removeAll()
                lastSelectedFileID = nil
            }
        }
    }

    public var selectedFiles: [DeviceFile] {
        filesInCurrentDirectory.filter { selectedFileIDs.contains($0.id) }
    }

    public var selectedFilesTotalSize: Int64 {
        selectedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    public var formattedSelectedSize: String {
        ByteCountFormatter.string(fromByteCount: selectedFilesTotalSize, countStyle: .file)
    }

    public var isAllSelected: Bool {
        !filteredFiles.isEmpty && filteredFiles.allSatisfy { selectedFileIDs.contains($0.id) }
    }

    public func toggleSelectAll() {
        if isAllSelected {
            selectedFileIDs.removeAll()
            lastSelectedFileID = nil
        } else {
            selectedFileIDs = Set(filteredFiles.map(\.id))
            lastSelectedFileID = filteredFiles.last?.id
        }
    }

    public func toggleSelection(for file: DeviceFile) {
        if selectedFileIDs.contains(file.id) {
            selectedFileIDs.remove(file.id)
            if lastSelectedFileID == file.id {
                lastSelectedFileID = selectedFileIDs.first
            }
        } else {
            selectedFileIDs.insert(file.id)
            lastSelectedFileID = file.id
        }
    }

    public func selectSingleFile(_ file: DeviceFile) {
        selectedFileIDs = [file.id]
        lastSelectedFileID = file.id
    }

    /// Selects a contiguous range of files from the last anchor item to the clicked item
    public func selectRange(to file: DeviceFile) {
        guard let anchorID = lastSelectedFileID,
              let anchorIdx = filteredFiles.firstIndex(where: { $0.id == anchorID }),
              let targetIdx = filteredFiles.firstIndex(where: { $0.id == file.id }) else {
            selectSingleFile(file)
            return
        }
        let lower = min(anchorIdx, targetIdx)
        let upper = max(anchorIdx, targetIdx)
        for i in lower...upper {
            selectedFileIDs.insert(filteredFiles[i].id)
        }
    }

    // Installed apps state
    @Published public var installedApps: [AppInfo] = []
    @Published public var appFilter: AppFilterType = .thirdParty
    @Published public var selectedApp: AppInfo?
    @Published public var installedPackages: [String] = []
    @Published public var isLoadingPackages: Bool = false

    // Storage Volumes state
    @Published public var storageVolumes: [StorageVolume] = []
    @Published public var selectedVolume: StorageVolume?

    // Device Clipboard state
    public enum ClipboardAction: String, Sendable {
        case copy = "Copy"
        case cut = "Cut"
    }

    public struct ClipboardItem: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { path }
        public let path: String
        public let name: String
        public let isDirectory: Bool

        public init(path: String, name: String, isDirectory: Bool) {
            self.path = path
            self.name = name
            self.isDirectory = isDirectory
        }
    }

    @Published public var clipboardItems: [ClipboardItem] = []
    @Published public var clipboardAction: ClipboardAction? = nil
    @Published public var isPasting: Bool = false

    public func copySelection() {
        let selected = selectedFiles
        guard !selected.isEmpty else { return }
        clipboardItems = selected.map { ClipboardItem(path: $0.path, name: $0.name, isDirectory: $0.isDirectory) }
        clipboardAction = .copy
    }

    public func cutSelection() {
        let selected = selectedFiles
        guard !selected.isEmpty else { return }
        clipboardItems = selected.map { ClipboardItem(path: $0.path, name: $0.name, isDirectory: $0.isDirectory) }
        clipboardAction = .cut
    }

    public func clearClipboard() {
        clipboardItems.removeAll()
        clipboardAction = nil
    }

    public func pasteClipboard(to destinationDirectory: String) async throws {
        guard let device = selectedDevice, !clipboardItems.isEmpty, let action = clipboardAction else { return }
        isPasting = true
        defer { isPasting = false }
        let paths = clipboardItems.map(\.path)
        if action == .copy {
            try await ADBManager.shared.copyOnDevice(serial: device.id, sourcePaths: paths, destinationDirectory: destinationDirectory)
        } else {
            try await ADBManager.shared.moveOnDevice(serial: device.id, sourcePaths: paths, destinationDirectory: destinationDirectory)
            clearClipboard()
        }
        loadFiles(at: destinationDirectory)
    }

    public func loadStorageVolumes() {
        guard let device = selectedDevice else { return }
        let serial = device.id
        Task { [weak self] in
            guard let self else { return }
            do {
                let volumes = try await ADBManager.shared.fetchStorageVolumes(serial: serial)
                guard self.selectedDevice?.id == serial else { return }
                self.storageVolumes = volumes
                if self.selectedVolume == nil || !volumes.contains(where: { $0.path == self.selectedVolume?.path }) {
                    self.selectedVolume = volumes.first
                }
                self.lastVolumeRefresh = Date()
            } catch {
                guard self.selectedDevice?.id == serial else { return }
                self.lastErrorMessage = error.localizedDescription
            }
        }
    }

    public func clearError() {
        lastErrorMessage = nil
    }

    public func switchStorageVolume(_ volume: StorageVolume) {
        self.selectedVolume = volume
        self.navigateTo(path: volume.path)
    }

    // Status / Messages
    @Published public var statusMessage: String = "Ready"
    /// A user-visible error from any background operation. Views render this as a
    /// dismissible banner instead of silently failing.
    @Published public var lastErrorMessage: String?
    @Published public var adbAvailable: Bool = true
    @Published public var isRefreshingDevices: Bool = false

    private var cancellables = Set<AnyCancellable>()
    private var scanTimer: Timer?
    private var fileLoadTask: Task<Void, Never>?
    private var packageLoadTask: Task<Void, Never>?
    private var uploadRefreshTask: Task<Void, Never>?
    private var fileLoadGeneration = UUID()
    private var packageLoadGeneration = UUID()
    private var lastVolumeRefresh = Date.distantPast
    private var emptyDeviceScanStreak = 0
    private var lastLoadedPath: String?

    public init() {
        startDevicePolling()
        setupTransferNotifications()
    }

    private func setupTransferNotifications() {
        NotificationCenter.default.publisher(for: .transferDidComplete)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                guard let self = self else { return }
                // Only reload files if an upload completed.
                // Avoid reloading on download completions to prevent wiping multi-selection and UI thrashing!
                if let dir = notification.object as? TransferDirection, dir == .upload {
                    self.scheduleUploadRefresh()
                }
            }
            .store(in: &cancellables)
    }

    /// Uploads complete one file at a time. Reloading after every single file
    /// made the browser flash "Loading files..." over and over when many small
    /// files were copied, so a burst is coalesced into one quiet refresh.
    private func scheduleUploadRefresh() {
        uploadRefreshTask?.cancel()
        uploadRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.loadFiles(
                at: self.currentPath,
                showLoadingIndicator: false,
                preserveSelection: true
            )
        }
    }

    public func startDevicePolling() {
        refreshDevices()
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Skip telemetry when the window is hidden to avoid needless USB
                // traffic and battery drain on the phone.
                let app = NSApplication.shared
                guard app.isActive || app.occlusionState.contains(.visible) else { return }
                self.refreshDevices()
            }
        }
    }

    public func refreshDevices() {
        guard !isRefreshingDevices else { return }
        isRefreshingDevices = true

        Task { [weak self] in
            guard let self else { return }
            async let devicesTask = ADBManager.shared.scanDevices()
            async let adbTask = ADBManager.shared.adbAvailability()
            let devices = await devicesTask
            let adbFound = await adbTask
            self.isRefreshingDevices = false
            self.adbAvailable = adbFound
            self.connectedDevices = devices

            let usable = devices.filter { $0.connectionState.isUsable }

            if usable.isEmpty, self.selectedDevice != nil {
                self.emptyDeviceScanStreak += 1
            } else if !usable.isEmpty {
                self.emptyDeviceScanStreak = 0
            }

            if let current = self.selectedDevice,
               let updated = usable.first(where: { $0.id == current.id }) {
                if updated != current {
                    self.selectedDevice = updated
                }
            } else if let current = self.selectedDevice,
                      !usable.contains(where: { $0.id == current.id }) {
                if usable.isEmpty {
                    // Transient adb scan hiccups during a heavy transfer should
                    // not wipe the browser. Wait for three consecutive empty scans.
                    guard self.emptyDeviceScanStreak >= 3 else { return }
                    self.selectedDevice = nil
                    self.storageVolumes = []
                    self.selectedVolume = nil
                    self.filesInCurrentDirectory = []
                    self.installedApps = []
                    self.installedPackages = []
                } else if let replacement = usable.first {
                    self.selectDevice(replacement)
                }
            } else if self.selectedDevice == nil, let first = usable.first {
                self.selectDevice(first)
            }

            // Keep free-space numbers current and notice newly inserted SD cards.
            if self.selectedDevice != nil,
               Date().timeIntervalSince(self.lastVolumeRefresh) > 15 {
                self.loadStorageVolumes()
            }
        }
    }

    /// Selects a device and resets all per-device state so the UI never shows
    /// files, apps, or storage belonging to a different phone.
    public func selectDevice(_ device: Device) {
        guard device.connectionState.isUsable else {
            lastErrorMessage = device.connectionState.guidance
            return
        }
        guard selectedDevice?.id != device.id else { return }

        uploadRefreshTask?.cancel()
        selectedDevice = device
        filesInCurrentDirectory = []
        lastLoadedPath = nil
        selectedFileIDs.removeAll()
        lastSelectedFileID = nil
        installedApps = []
        installedPackages = []
        selectedApp = nil
        storageVolumes = []
        selectedVolume = nil
        lastVolumeRefresh = .distantPast

        loadStorageVolumes()

        switch currentSection {
        case .files, .downloads, .music:
            loadFiles(at: currentPath)
        case .apps:
            loadPackages()
        default:
            break
        }
    }

    public func navigateTo(path: String) {
        uploadRefreshTask?.cancel()
        currentSection = .files(path: path)
        if currentPath == path, lastLoadedPath == path {
            // Already showing this folder: refresh quietly instead of hiding the list.
            selectedFileIDs.removeAll()
            lastSelectedFileID = nil
            loadFiles(at: path, showLoadingIndicator: false)
            return
        }
        currentPath = path
        selectedFileIDs.removeAll()
        lastSelectedFileID = nil
        // Clear the old folder so the browser shows a spinner instead of the
        // previous folder's files while the new listing loads.
        filesInCurrentDirectory = []
        loadFiles(at: path)
    }

    public func loadFiles(
        at path: String,
        showLoadingIndicator: Bool = true,
        preserveSelection: Bool = false
    ) {
        guard let device = selectedDevice, device.connectionState.isUsable else { return }
        let requestedPath = path.isEmpty ? "/sdcard" : path

        fileLoadTask?.cancel()
        let generation = UUID()
        fileLoadGeneration = generation
        // Only show the full-screen spinner for a folder we have not loaded yet.
        // Re-listing the same folder (uploads, refresh, delete) never hides the
        // current list, even if that folder is empty.
        if showLoadingIndicator
            && filesInCurrentDirectory.isEmpty
            && lastLoadedPath != requestedPath {
            isLoadingFiles = true
        }
        if !preserveSelection {
            selectedFileIDs.removeAll()
            lastSelectedFileID = nil
        }

        fileLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let files = try await ADBManager.shared.listDirectory(serial: device.id, path: requestedPath)
                guard !Task.isCancelled, self.fileLoadGeneration == generation else { return }
                self.filesInCurrentDirectory = files
                self.currentPath = requestedPath
                self.lastLoadedPath = requestedPath
                self.isLoadingFiles = false
                if preserveSelection {
                    let validIDs = Set(files.map(\.id))
                    self.selectedFileIDs.formIntersection(validIDs)
                    if let anchor = self.lastSelectedFileID, !validIDs.contains(anchor) {
                        self.lastSelectedFileID = self.selectedFileIDs.first
                    }
                }
                self.lastErrorMessage = nil
            } catch {
                guard !Task.isCancelled, self.fileLoadGeneration == generation else { return }
                if requestedPath != "/sdcard" {
                    // The selected volume or folder may belong to the previous
                    // phone. Fall back to internal storage instead of showing an
                    // empty browser.
                    self.loadFiles(
                        at: "/sdcard",
                        showLoadingIndicator: showLoadingIndicator,
                        preserveSelection: preserveSelection
                    )
                } else {
                    self.isLoadingFiles = false
                    self.lastErrorMessage = "Could not open \(requestedPath): \(error.localizedDescription)"
                }
            }
        }
    }

    public func loadPackages(filter: AppFilterType? = nil) {
        guard let device = selectedDevice, device.connectionState.isUsable else { return }
        let currentFilter = filter ?? appFilter
        if let f = filter {
            self.appFilter = f
        }

        packageLoadTask?.cancel()
        let generation = UUID()
        packageLoadGeneration = generation
        isLoadingPackages = true

        packageLoadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let apps = try await ADBManager.shared.listApps(serial: device.id, filter: currentFilter)
                guard !Task.isCancelled, self.packageLoadGeneration == generation else { return }
                self.installedApps = apps
                self.installedPackages = apps.map(\.packageName)
                self.isLoadingPackages = false
                self.lastErrorMessage = nil
            } catch {
                guard !Task.isCancelled, self.packageLoadGeneration == generation else { return }
                self.isLoadingPackages = false
                self.lastErrorMessage = "Could not load installed apps: \(error.localizedDescription)"
            }
        }
    }

    public var filteredFiles: [DeviceFile] {
        if searchText.isEmpty {
            return filesInCurrentDirectory
        }
        return filesInCurrentDirectory.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }
}
