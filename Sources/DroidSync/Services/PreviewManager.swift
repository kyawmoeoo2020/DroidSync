import Foundation
import QuickLookUI
import CryptoKit

@MainActor
public final class PreviewManager: ObservableObject {
    public static let shared = PreviewManager()

    @Published public var previewURL: URL?
    @Published public var isPreviewing: Bool = false
    @Published public var isPresenting: Bool = false
    @Published public var isLoading: Bool = false
    @Published public var progress: Double = 0
    @Published public var errorMessage: String?
    @Published public var previewTitle: String = ""

    /// Files larger than this are refused: Quick Look must download the whole
    /// file first, so silently pulling several gigabytes is not acceptable.
    public static let maximumPreviewBytes: Int64 = 1_500 * 1024 * 1024

    private let cacheDir: URL
    private var cancellation: TransferCancellationToken?
    private var currentLocalURL: URL?

    private init() {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("DroidSyncPreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        self.cacheDir = temp
        pruneOldPreviews()
    }

    public func quickLook(remotePath: String, filename: String, serial: String, expectedSize: Int64 = 0) async {
        guard !isLoading else { return }

        if expectedSize > Self.maximumPreviewBytes {
            let size = ByteCountFormatter.string(fromByteCount: expectedSize, countStyle: .file)
            errorMessage = "\(filename) is \(size). Quick Look needs to download the whole file first, so please download it with the arrow button instead."
            isPresenting = true
            isPreviewing = false
            return
        }

        let localURL = cacheURL(for: remotePath, filename: filename)
        currentLocalURL = localURL
        previewTitle = filename
        errorMessage = nil
        progress = 0
        isLoading = true
        isPresenting = true
        isPreviewing = false

        // Reuse a complete cached copy instead of pulling the same photo twice.
        if FileManager.default.fileExists(atPath: localURL.path),
           expectedSize == 0 || fileSize(at: localURL) >= expectedSize {
            previewURL = localURL
            isPreviewing = true
            isLoading = false
            return
        }

        let token = TransferCancellationToken()
        cancellation = token
        defer {
            cancellation = nil
            isLoading = false
        }

        do {
            try await ADBManager.shared.pullFileWithProgress(
                serial: serial,
                remotePath: remotePath,
                localURL: localURL,
                totalBytes: expectedSize,
                cancellation: token
            ) { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self, self.cancellation === token else { return }
                    if let pct = update.percentage {
                        self.progress = min(1.0, max(0.0, pct / 100.0))
                    }
                }
            }
            guard !Task.isCancelled else { return }
            previewURL = localURL
            isPreviewing = true
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: localURL)
        } catch {
            errorMessage = "Preview failed: \(error.localizedDescription)"
        }
    }

    public func quickLook(file: DeviceFile, serial: String) async {
        guard !file.isDirectory else { return }
        await quickLook(
            remotePath: file.path,
            filename: file.name,
            serial: serial,
            expectedSize: file.sizeBytes
        )
    }

    public func cancelPreview() {
        cancellation?.cancel()
        cancellation = nil
        isLoading = false
        progress = 0
        if let url = currentLocalURL {
            try? FileManager.default.removeItem(at: url)
        }
        closePreview()
    }

    public func closePreview() {
        isPreviewing = false
        isPresenting = false
        previewURL = nil
        progress = 0
        errorMessage = nil
        currentLocalURL = nil
    }

    // MARK: - Cache

    private func cacheURL(for remotePath: String, filename: String) -> URL {
        let digest = SHA256.hash(data: Data(remotePath.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let ext = (filename as NSString).pathExtension
        let name = ext.isEmpty ? digest : "\(digest).\(ext)"
        return cacheDir.appendingPathComponent(name)
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    private func pruneOldPreviews() {
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDir,
            includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
