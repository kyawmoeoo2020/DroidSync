import SwiftUI

public struct MainView: View {
    @StateObject private var appState = AppState()
    @ObservedObject private var recording = ScreenRecordingManager.shared

    public init() {}

    public var body: some View {
        NavigationSplitView {
            SidebarView(appState: appState)
        } detail: {
            VStack(spacing: 0) {
                if recording.isRecording {
                    RecordingBanner(manager: recording)
                }

                switch appState.currentSection {
                case .dashboard:
                    DashboardView(appState: appState)
                case .photos:
                    PhotoGalleryView(appState: appState)
                case .files, .downloads, .music:
                    FileBrowserView(appState: appState)
                case .apps:
                    AppManagerView(appState: appState)
                case .storageLens:
                    StorageLensView(appState: appState)
                case .wirelessPair:
                    WirelessPairView(appState: appState)
                }

                TransferQueueBar()
            }
            .navigationTitle(navigationTitle)
        }
        .frame(minWidth: 900, minHeight: 600)
        .overlay(alignment: .top) {
            if let message = appState.lastErrorMessage {
                ErrorBanner(message: message) {
                    appState.clearError()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: appState.lastErrorMessage)
    }

    private var navigationTitle: String {
        if let device = appState.selectedDevice {
            return device.name
        }
        return "DroidSync"
    }
}

private struct ErrorBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(message)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(PlainButtonStyle())
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

private struct RecordingBanner: View {
    @ObservedObject var manager: ScreenRecordingManager

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
            Text("Recording phone screen")
                .font(.callout)
                .fontWeight(.medium)
            Text(manager.formattedDuration)
                .font(.system(.callout, design: .monospaced))
                .foregroundColor(.secondary)
            Spacer()
            if manager.isSaving {
                ProgressView()
                    .scaleEffect(0.7)
            } else {
                Button("Stop & Save") {
                    Task { await manager.stopAndSave() }
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.red.opacity(0.08))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
