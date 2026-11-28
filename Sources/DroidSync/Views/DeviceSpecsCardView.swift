import SwiftUI
import AppKit

public struct DeviceSpecsCardView: View {
    let device: Device

    public init(device: Device) {
        self.device = device
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("System Specifications & Diagnostics", systemImage: "info.circle.fill")
                    .font(.headline)
                    .foregroundColor(.primary)

                Spacer()

                Text("Real-Time ADB Telemetry")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 16) {
                // MARK: - Hardware Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.purple.opacity(0.15))
                                .frame(width: 24, height: 24)
                            Image(systemName: "cpu.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.purple)
                        }
                        Text("Hardware Specifications")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }

                    Divider()

                    // Processor / SoC
                    SpecItemRow(
                        icon: "cpu",
                        color: .purple,
                        label: "Processor",
                        value: device.hardware.processor,
                        detail: "\(device.hardware.cpuArchitecture) • \(device.hardware.cpuCores) Cores"
                    )

                    // RAM / Memory
                    VStack(alignment: .leading, spacing: 6) {
                        SpecItemRow(
                            icon: "memorychip.fill",
                            color: .blue,
                            label: "Memory (RAM)",
                            value: device.hardware.formattedTotalRam,
                            detail: device.hardware.availableRamBytes > 0
                                ? "\(device.hardware.formattedAvailableRam) Free"
                                : nil
                        )

                        if device.hardware.totalRamBytes > 0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(Color.secondary.opacity(0.2))
                                        .frame(height: 6)

                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .leading, endPoint: .trailing))
                                        .frame(width: max(4, geo.size.width * CGFloat(device.hardware.ramUsedPercentage)), height: 6)
                                }
                            }
                            .frame(height: 6)
                        }
                    }

                    // Display
                    SpecItemRow(
                        icon: "display",
                        color: .teal,
                        label: "Display Screen",
                        value: device.hardware.displayResolution.isEmpty ? "Standard Display" : device.hardware.displayResolution,
                        detail: device.hardware.displayDensityDpi > 0 ? "\(device.hardware.displayDensityDpi) DPI Density" : nil
                    )

                    // Battery System
                    SpecItemRow(
                        icon: "bolt.batteryblock.fill",
                        color: .green,
                        label: "Battery Power",
                        value: "\(device.batteryLevel)% • \(device.hardware.batteryTech)",
                        detail: device.hardware.batteryVoltageMv > 0
                            ? "\(device.hardware.batteryVoltageMv) mV • \(String(format: "%.1f°C", device.batteryTempCelsius))"
                            : String(format: "%.1f°C Live Temp", device.batteryTempCelsius)
                    )
                }
                .padding(16)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(12)

                // MARK: - Software & System Card
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.orange.opacity(0.15))
                                .frame(width: 24, height: 24)
                            Image(systemName: "gearshape.2.fill")
                                .font(.system(size: 12))
                                .foregroundColor(.orange)
                        }
                        Text("Software & Firmware")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }

                    Divider()

                    // Android Version & API
                    SpecItemRow(
                        icon: "gearshape.fill",
                        color: .orange,
                        label: "Operating System",
                        value: device.osVersion,
                        detail: device.software.apiLevel > 0 ? "API Level \(device.software.apiLevel)" : nil
                    )

                    // Security Patch
                    SpecItemRow(
                        icon: "shield.checkerboard",
                        color: .green,
                        label: "Security Patch",
                        value: device.software.securityPatch.isEmpty ? "Official Firmware" : device.software.securityPatch,
                        detail: "Verified Security Baseline"
                    )

                    // Build Number
                    SpecItemRow(
                        icon: "hammer.fill",
                        color: .indigo,
                        label: "Firmware Build",
                        value: device.software.buildNumber.isEmpty ? "Official Vendor Build" : device.software.buildNumber,
                        detail: "\(device.manufacturer) (\(device.model))"
                    )

                    // Linux Kernel
                    SpecItemRow(
                        icon: "terminal.fill",
                        color: .gray,
                        label: "Linux Kernel",
                        value: device.software.kernelVersion.isEmpty ? "Android Linux Kernel" : device.software.kernelVersion,
                        detail: "AOSP Architecture"
                    )

                    // Wireless IP / Network
                    SpecItemRow(
                        icon: "wifi",
                        color: .cyan,
                        label: "Network / Wi-Fi IP",
                        value: device.software.ipAddress.isEmpty ? (device.connectionType == .wifi ? device.id : "USB Connected") : device.software.ipAddress,
                        detail: device.connectionType == .wifi ? "Wireless Debugging Mode" : "High-Speed USB Link"
                    )
                }
                .padding(16)
                .background(Color(NSColor.controlBackgroundColor))
                .cornerRadius(12)
            }
        }
    }
}

private struct SpecItemRow: View {
    let icon: String
    let color: Color
    let label: String
    let value: String
    let detail: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.12))
                    .frame(width: 26, height: 26)
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundColor(color)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(label)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }

                Text(value)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                if let det = detail, !det.isEmpty {
                    Text(det)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}
