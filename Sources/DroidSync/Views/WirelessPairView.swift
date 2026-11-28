import SwiftUI

public struct WirelessPairView: View {
    @ObservedObject var appState: AppState
    @State private var ipAddress = ""
    @State private var pairingPort = ""
    @State private var pairingCode = ""
    @State private var connectPort = "5555"
    @State private var statusText = ""
    @State private var isProcessing = false
    @State private var isError = false
    @AppStorage("wirelessLastHost") private var savedHost = ""
    @AppStorage("wirelessLastConnectPort") private var savedConnectPort = "5555"

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Wireless ADB Pairing")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("Connect your Android phone completely wire-free over your local Wi-Fi.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Divider()

                // Step 1: Phone instructions
                VStack(alignment: .leading, spacing: 10) {
                    Text("Step 1: On your Android Phone (Android 11+)")
                        .font(.headline)

                    VStack(alignment: .leading, spacing: 6) {
                        InstructionRow(number: "1", text: "Ensure your Mac and phone are on the **same Wi-Fi network**.")
                        InstructionRow(number: "2", text: "Go to **Settings > System > Developer options**.")
                        InstructionRow(number: "3", text: "Turn on **Wireless debugging**.")
                        InstructionRow(number: "4", text: "Tap on **'Pair device with pairing code'**.")
                        InstructionRow(number: "5", text: "Note the **IP address, port, and 6-digit pairing code** shown on screen.")
                    }
                    .padding(14)
                    .background(Color(NSColor.controlBackgroundColor))
                    .cornerRadius(8)
                }

                // Step 2: Input fields
                VStack(alignment: .leading, spacing: 14) {
                    Text("Step 2: Enter Pairing Credentials")
                        .font(.headline)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Phone IP Address")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("e.g. 192.168.1.105", text: $ipAddress)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 180)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Pairing Port")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("e.g. 38472", text: $pairingPort)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 100)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("6-Digit Code")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("e.g. 123456", text: $pairingCode)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 120)
                        }
                    }

                    HStack {
                        Button(action: pairDevice) {
                            if isProcessing {
                                ProgressView().scaleEffect(0.7)
                            } else {
                                Text("Pair Device")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(ipAddress.isEmpty || pairingPort.isEmpty || pairingCode.isEmpty || isProcessing)

                        Spacer()
                    }
                }

                // Step 3: Direct Connect
                VStack(alignment: .leading, spacing: 12) {
                    Text("Already Paired? Direct Connect")
                        .font(.headline)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Connect Port")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            TextField("Port", text: $connectPort)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                                .frame(width: 100)
                        }

                        Button("Connect via Wi-Fi") {
                            connectDirect()
                        }
                        .buttonStyle(.bordered)
                        .disabled(ipAddress.isEmpty || connectPort.isEmpty || isProcessing)

                        Button("Disconnect") {
                            disconnectDevice()
                        }
                        .buttonStyle(.bordered)
                        .disabled(ipAddress.isEmpty || connectPort.isEmpty || isProcessing)
                    }

                    if !savedHost.isEmpty {
                        Text("Last used: \(savedHost):\(savedConnectPort)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                if !statusText.isEmpty {
                    HStack {
                        Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                            .foregroundColor(isError ? .orange : .accentColor)
                        Text(statusText)
                            .font(.subheadline)
                            .textSelection(.enabled)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((isError ? Color.orange : Color.accentColor).opacity(0.12))
                    .cornerRadius(8)
                }
            }
            .padding(24)
        }
        .onAppear {
            if ipAddress.isEmpty, !savedHost.isEmpty {
                ipAddress = savedHost
            }
            if connectPort == "5555", !savedConnectPort.isEmpty {
                connectPort = savedConnectPort
            }
        }
    }

    private func pairDevice() {
        guard let pPort = Int(pairingPort), (1...65535).contains(pPort) else {
            statusText = "Pairing port must be a number between 1 and 65535."
            isError = true
            return
        }
        let code = pairingCode.trimmingCharacters(in: .whitespaces)
        guard code.count >= 4 else {
            statusText = "Enter the pairing code shown on your phone."
            isError = true
            return
        }
        let host = ipAddress.trimmingCharacters(in: .whitespaces)
        guard isValidHost(host) else {
            statusText = "Enter a valid phone IP address, for example 192.168.1.105."
            isError = true
            return
        }

        isProcessing = true
        statusText = "Pairing with \(host):\(pPort)..."
        isError = false

        Task {
            do {
                let res = try await ADBManager.shared.pairWireless(host: host, port: pPort, code: code)
                await MainActor.run {
                    self.statusText = "Pairing Result: \(res.trimmingCharacters(in: .whitespacesAndNewlines))"
                    self.isError = res.localizedCaseInsensitiveContains("failed")
                        || res.localizedCaseInsensitiveContains("cannot")
                    self.isProcessing = false
                    self.savedHost = host
                    self.savedConnectPort = self.connectPort
                    self.appState.refreshDevices()
                }
            } catch {
                await MainActor.run {
                    self.statusText = "Failed to pair: \(error.localizedDescription)"
                    self.isError = true
                    self.isProcessing = false
                }
            }
        }
    }

    private func connectDirect() {
        guard let cPort = Int(connectPort), (1...65535).contains(cPort) else {
            statusText = "Connect port must be a number between 1 and 65535."
            isError = true
            return
        }
        let host = ipAddress.trimmingCharacters(in: .whitespaces)
        guard isValidHost(host) else {
            statusText = "Enter a valid phone IP address, for example 192.168.1.105."
            isError = true
            return
        }

        isProcessing = true
        statusText = "Connecting to \(host):\(cPort)..."
        isError = false

        Task {
            do {
                let res = try await ADBManager.shared.connectWireless(host: host, port: cPort)
                await MainActor.run {
                    self.statusText = "Connect Result: \(res.trimmingCharacters(in: .whitespacesAndNewlines))"
                    self.isError = !res.localizedCaseInsensitiveContains("connected to")
                    self.isProcessing = false
                    self.savedHost = host
                    self.savedConnectPort = self.connectPort
                    self.appState.refreshDevices()
                }
            } catch {
                await MainActor.run {
                    self.statusText = "Failed to connect: \(error.localizedDescription)"
                    self.isError = true
                    self.isProcessing = false
                }
            }
        }
    }

    private func disconnectDevice() {
        guard let cPort = Int(connectPort) else { return }
        let host = ipAddress.trimmingCharacters(in: .whitespaces)
        isProcessing = true
        statusText = "Disconnecting \(host):\(cPort)..."

        Task {
            do {
                let res = try await ADBManager.shared.disconnectWireless(host: host, port: cPort)
                await MainActor.run {
                    self.statusText = res.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.isError = false
                    self.isProcessing = false
                    self.appState.refreshDevices()
                }
            } catch {
                await MainActor.run {
                    self.statusText = "Failed to disconnect: \(error.localizedDescription)"
                    self.isError = true
                    self.isProcessing = false
                }
            }
        }
    }

    private func isValidHost(_ host: String) -> Bool {
        // Accept IPv4/hostname-style addresses; adb also accepts mDNS names.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_:"))
        return !host.isEmpty && host.rangeOfCharacter(from: allowed.inverted) == nil
    }
}

private struct InstructionRow: View {
    let number: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(width: 20, height: 20)
                Text(number)
                    .font(.caption2)
                    .fontWeight(.bold)
            }
            Text(text)
                .font(.subheadline)
        }
    }
}
