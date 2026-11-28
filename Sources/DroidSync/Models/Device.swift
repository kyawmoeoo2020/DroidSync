import Foundation

public enum DevicePlatform: String, Codable, CaseIterable, Sendable {
    case android = "Android"
}

public enum ConnectionType: String, Codable, CaseIterable, Sendable {
    case usb = "USB"
    case wifi = "Wi-Fi"
}

/// The raw state reported by `adb devices`. Only `.connected` devices can be used;
/// the other states exist so the UI can explain what the user needs to do next.
public enum DeviceConnectionState: String, Codable, Sendable {
    case connected = "device"
    case unauthorized = "unauthorized"
    case offline = "offline"
    case unknown = "unknown"

    public var isUsable: Bool { self == .connected }

    public var guidance: String? {
        switch self {
        case .connected: return nil
        case .unauthorized: return "Tap \"Allow\" on your phone to authorize this Mac."
        case .offline: return "Device is offline. Reconnect the cable or restart wireless ADB."
        case .unknown: return "Device is not ready yet. Try reconnecting it."
        }
    }
}

public struct StorageInfo: Equatable, Hashable, Sendable {
    public var totalBytes: Int64
    public var freeBytes: Int64
    public var usedBytes: Int64 {
        max(0, totalBytes - freeBytes)
    }
    public var usedPercentage: Double {
        guard totalBytes > 0 else { return 0.0 }
        return Double(usedBytes) / Double(totalBytes)
    }

    public init(totalBytes: Int64 = 0, freeBytes: Int64 = 0) {
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }

    public var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    public var formattedUsed: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }

    public var formattedFree: String {
        ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
    }
}

public struct DeviceHardwareSpecs: Equatable, Hashable, Sendable {
    public var processor: String // e.g. "Qualcomm Snapdragon 8 Gen 2" or "Google Tensor G3"
    public var cpuArchitecture: String // e.g. "arm64-v8a"
    public var cpuCores: Int // e.g. 8
    public var totalRamBytes: Int64 // e.g. 12884901888 (12 GB)
    public var availableRamBytes: Int64
    public var displayResolution: String // e.g. "1440 x 3120"
    public var displayDensityDpi: Int // e.g. 480
    public var batteryVoltageMv: Int // e.g. 4150
    public var batteryTech: String // e.g. "Li-ion"

    public init(
        processor: String = "ARM Processor",
        cpuArchitecture: String = "arm64-v8a",
        cpuCores: Int = 8,
        totalRamBytes: Int64 = 0,
        availableRamBytes: Int64 = 0,
        displayResolution: String = "",
        displayDensityDpi: Int = 0,
        batteryVoltageMv: Int = 0,
        batteryTech: String = "Li-ion"
    ) {
        self.processor = processor
        self.cpuArchitecture = cpuArchitecture
        self.cpuCores = cpuCores
        self.totalRamBytes = totalRamBytes
        self.availableRamBytes = availableRamBytes
        self.displayResolution = displayResolution
        self.displayDensityDpi = displayDensityDpi
        self.batteryVoltageMv = batteryVoltageMv
        self.batteryTech = batteryTech
    }

    public var formattedTotalRam: String {
        guard totalRamBytes > 0 else { return "Unknown" }
        return ByteCountFormatter.string(fromByteCount: totalRamBytes, countStyle: .memory)
    }

    public var formattedAvailableRam: String {
        guard availableRamBytes > 0 else { return "Unknown" }
        return ByteCountFormatter.string(fromByteCount: availableRamBytes, countStyle: .memory)
    }

    public var ramUsedPercentage: Double {
        guard totalRamBytes > 0 else { return 0.0 }
        let used = max(0, totalRamBytes - availableRamBytes)
        return Double(used) / Double(totalRamBytes)
    }
}

public struct DeviceSoftwareSpecs: Equatable, Hashable, Sendable {
    public var apiLevel: Int // e.g. 34
    public var securityPatch: String // e.g. "2024-10-05"
    public var buildNumber: String // e.g. "UQ1A.240205.004"
    public var kernelVersion: String // e.g. "5.15.137-android14"
    public var ipAddress: String // e.g. "192.168.1.155"
    public var selinuxStatus: String // e.g. "Enforcing"

    public init(
        apiLevel: Int = 0,
        securityPatch: String = "",
        buildNumber: String = "",
        kernelVersion: String = "",
        ipAddress: String = "",
        selinuxStatus: String = "Enforcing"
    ) {
        self.apiLevel = apiLevel
        self.securityPatch = securityPatch
        self.buildNumber = buildNumber
        self.kernelVersion = kernelVersion
        self.ipAddress = ipAddress
        self.selinuxStatus = selinuxStatus
    }
}

public struct Device: Identifiable, Equatable, Hashable, Sendable {
    public let id: String // Serial or IP:Port
    public var name: String // e.g. "Pixel 8 Pro"
    public var manufacturer: String // e.g. "Google"
    public var model: String
    public var platform: DevicePlatform
    public var connectionType: ConnectionType
    public var osVersion: String // e.g. "Android 15"
    public var batteryLevel: Int // 0 - 100
    public var isCharging: Bool
    public var batteryTempCelsius: Double
    public var storage: StorageInfo
    public var hardware: DeviceHardwareSpecs
    public var software: DeviceSoftwareSpecs
    public var isConnected: Bool
    public var connectionState: DeviceConnectionState

    public init(
        id: String,
        name: String = "Android Device",
        manufacturer: String = "Generic",
        model: String = "Unknown",
        platform: DevicePlatform = .android,
        connectionType: ConnectionType = .usb,
        osVersion: String = "Android",
        batteryLevel: Int = 100,
        isCharging: Bool = false,
        batteryTempCelsius: Double = 25.0,
        storage: StorageInfo = StorageInfo(),
        hardware: DeviceHardwareSpecs = DeviceHardwareSpecs(),
        software: DeviceSoftwareSpecs = DeviceSoftwareSpecs(),
        isConnected: Bool = true,
        connectionState: DeviceConnectionState = .connected
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.model = model
        self.platform = platform
        self.connectionType = connectionType
        self.osVersion = osVersion
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.batteryTempCelsius = batteryTempCelsius
        self.storage = storage
        self.hardware = hardware
        self.software = software
        self.isConnected = isConnected
        self.connectionState = connectionState
    }
}
