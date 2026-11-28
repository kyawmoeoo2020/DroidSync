import Foundation
import AppKit
import Combine

/// Owns the phone screen-recording session so it survives view changes.
/// Previously the session lived inside `DashboardView`; navigating away lost the
/// Stop button while the phone kept recording until its 3-minute limit.
@MainActor
public final class ScreenRecordingManager: ObservableObject {
    public static let shared = ScreenRecordingManager()

    @Published public private(set) var isRecording = false
    @Published public private(set) var isSaving = false
    @Published public private(set) var durationSeconds = 0
    @Published public private(set) var statusMessage: String?

    private var session: ADBManager.ScreenRecordingSession?
    private var timer: Timer?

    private init() {}

    public var hasPendingRecording: Bool { session != nil }

    public var formattedDuration: String {
        String(format: "%02d:%02d", durationSeconds / 60, durationSeconds % 60)
    }

    public func clearStatus() {
        statusMessage = nil
    }

    /// Starts recording, or saves the current recording if one is in progress.
    public func toggle(serial: String) async {
        if session != nil {
            await stopAndSave()
        } else {
            await start(serial: serial)
        }
    }

    public func start(serial: String) async {
        guard session == nil else { return }
        statusMessage = "Starting screen recording..."
        do {
            let newSession = try await ADBManager.shared.startScreenRecording(serial: serial)
            session = newSession
            durationSeconds = 0
            isRecording = true
            statusMessage = "Recording phone screen..."
            startTimer()
        } catch {
            statusMessage = "Recording error: \(error.localizedDescription)"
        }
    }

    /// Stops recording, asks where to save, and pulls the MP4 to the Mac.
    public func stopAndSave() async {
        guard let session else { return }
        timer?.invalidate()
        timer = nil
        isRecording = false
        isSaving = true
        defer {
            isSaving = false
            self.session = nil
            durationSeconds = 0
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let defaultName = "DroidSync_Recording_\(formatter.string(from: Date())).mp4"

        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.title = "Save Screen Recording"

        guard panel.runModal() == .OK, let destination = panel.url else {
            await ADBManager.shared.discardScreenRecording(session: session)
            statusMessage = "Recording discarded."
            return
        }

        statusMessage = "Saving screen recording..."
        do {
            try await ADBManager.shared.stopScreenRecording(session: session, destinationURL: destination)
            statusMessage = "Screen recording saved: \(destination.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            statusMessage = "Failed to save recording: \(error.localizedDescription)"
        }
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.durationSeconds += 1
                if let session = self.session, !session.isRunning {
                    // The phone's 180-second limit ended the recording.
                    self.timer?.invalidate()
                    self.timer = nil
                    self.isRecording = false
                    self.statusMessage = "Recording reached the 3-minute limit. Save it to keep the video."
                }
            }
        }
    }
}
