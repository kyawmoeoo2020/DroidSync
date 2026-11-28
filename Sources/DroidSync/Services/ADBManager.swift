import Foundation
import Darwin
import os
import AppKit

public struct FileTransferProgress: Sendable {
    public var percentage: Double?
    public var transferredBytes: Int64
    public var totalBytes: Int64
    public var speedBytesPerSec: Double
    public var currentSubfile: String?
    public var etaSeconds: TimeInterval?

    public init(
        percentage: Double? = nil,
        transferredBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        speedBytesPerSec: Double = 0,
        currentSubfile: String? = nil,
        etaSeconds: TimeInterval? = nil
    ) {
        self.percentage = percentage
        self.transferredBytes = transferredBytes
        self.totalBytes = totalBytes
        self.speedBytesPerSec = speedBytesPerSec
        self.currentSubfile = currentSubfile
        self.etaSeconds = etaSeconds
    }
}

private final class ActiveProcessHolder: @unchecked Sendable {
    private var process: Process?
    private var isTerminatedByUser: Bool = false
    private let lock = NSLock()

    func set(_ proc: Process?) {
        lock.withLock {
            self.process = proc
            if proc == nil {
                self.isTerminatedByUser = false
            }
        }
    }

    func terminate() {
        lock.withLock {
            self.isTerminatedByUser = true
            if let p = self.process, p.isRunning {
                p.terminate()
            }
        }
    }

    var wasCancelled: Bool {
        lock.withLock { isTerminatedByUser }
    }
}

/// A per-operation cancellation handle. Each transfer, preview, or screenshot
/// gets its own token so cancelling one operation can never terminate another.
public final class TransferCancellationToken: @unchecked Sendable {
    private let holder = ActiveProcessHolder()

    public init() {}

    public func cancel() {
        holder.terminate()
    }

    fileprivate func bind(_ process: Process?) {
        holder.set(process)
    }

    fileprivate var wasCancelled: Bool {
        holder.wasCancelled
    }
}

public final class ADBManager: @unchecked Sendable {
    public static let shared = ADBManager()

    private let logger = Logger(subsystem: "com.kyawmoeoo.droidsync", category: "ADB")
    private var cachedAdbPath: String?
    private let activeProcessHolder = ActiveProcessHolder()

    private struct CachedStaticSpecs: Sendable {
        var name: String
        var manufacturer: String
        var model: String
        var osVersion: String
        var hardware: DeviceHardwareSpecs
        var software: DeviceSoftwareSpecs
        var ipFetchedAt: Date
    }

    private var specsCache: [String: CachedStaticSpecs] = [:]
    private let specsLock = NSLock()

    private var cachedScrcpyPath: String?
    private var didResolveScrcpy = false
    private let scrcpyLock = NSLock()

    private static let lsDateFormatters: [DateFormatter] = {
        let f1 = DateFormatter()
        f1.locale = Locale(identifier: "en_US_POSIX")
        f1.dateFormat = "yyyy-MM-dd HH:mm"

        let f2 = DateFormatter()
        f2.locale = Locale(identifier: "en_US_POSIX")
        f2.dateFormat = "MMM d HH:mm"

        let f3 = DateFormatter()
        f3.locale = Locale(identifier: "en_US_POSIX")
        f3.dateFormat = "MMM d yyyy"

        return [f1, f2, f3]
    }()

    private static func parseLsDate(_ string: String) -> Date? {
        let clean = string.trimmingCharacters(in: .whitespaces)
        for formatter in lsDateFormatters {
            if let d = formatter.date(from: clean) {
                return d
            }
        }
        return nil
    }

    public init() {}

    /// Automatically discovers ADB on macOS
    public func resolveAdbPath() -> String? {
        if let cached = cachedAdbPath, FileManager.default.isExecutableFile(atPath: cached) {
            return cached
        }

        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        let possiblePaths = [
            "\(homeDir)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb"
        ]

        for path in possiblePaths {
            if FileManager.default.isExecutableFile(atPath: path) {
                cachedAdbPath = path
                return path
            }
        }

        // Try 'which adb' via shell
        let shellCheck = runProcess(executable: "/usr/bin/which", arguments: ["adb"])
        let output = shellCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        if !output.isEmpty && FileManager.default.isExecutableFile(atPath: output) {
            cachedAdbPath = output
            return output
        }

        return nil
    }

    /// Sets a manual custom ADB path
    public func setCustomAdbPath(_ path: String) {
        if FileManager.default.isExecutableFile(atPath: path) {
            cachedAdbPath = path
        }
    }

    /// Async ADB availability check that never blocks the main thread.
    public func adbAvailability() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.resolveAdbPath() != nil)
            }
        }
    }

    public struct ProcessExecutionResult: Sendable {
        public let stdout: String
        public let stderr: String
        public let exitCode: Int32

        public var combinedOutput: String {
            if stdout.isEmpty { return stderr }
            if stderr.isEmpty { return stdout }
            return "\(stdout)\n\(stderr)"
        }
    }

    /// Run any arbitrary process asynchronously with full stdout/stderr capture
    public func runProcessDetailed(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) -> ProcessExecutionResult {
        let process = Process()
        let pipe = Pipe()
        let errorPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = errorPipe

        if let env = environment {
            process.environment = env
        }

        final class PipeDataBox: @unchecked Sendable {
            var data = Data()
        }
        let outBox = PipeDataBox()
        let errBox = PipeDataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.data = pipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        do {
            try process.run()
            group.wait()
            process.waitUntilExit()

            let stdoutStr = String(data: outBox.data, encoding: .utf8) ?? ""
            let stderrStr = String(data: errBox.data, encoding: .utf8) ?? ""
            return ProcessExecutionResult(stdout: stdoutStr, stderr: stderrStr, exitCode: process.terminationStatus)
        } catch {
            return ProcessExecutionResult(stdout: "", stderr: error.localizedDescription, exitCode: -1)
        }
    }

    /// Run any arbitrary process asynchronously
    @discardableResult
    public func runProcess(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil
    ) -> String {
        let res = runProcessDetailed(executable: executable, arguments: arguments, environment: environment)
        if !res.stdout.isEmpty {
            return res.stdout
        }
        return res.stderr
    }

    /// Execute an ADB command with detailed status
    public func executeAdbDetailed(_ arguments: [String]) async throws -> ProcessExecutionResult {
        guard let adb = resolveAdbPath() else {
            throw NSError(
                domain: "ADBManager",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "ADB not found. Please ensure Android SDK platform-tools is installed."]
            )
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let res = self.runProcessDetailed(executable: adb, arguments: arguments)
                continuation.resume(returning: res)
            }
        }
    }

    /// Execute an ADB command
    public func executeAdb(_ arguments: [String]) async throws -> String {
        let res = try await executeAdbDetailed(arguments)
        if !res.stdout.isEmpty {
            return res.stdout
        }
        return res.stderr
    }

    /// Executes an ADB command and throws when the command reported a failure.
    /// Android's `rm`, `mkdir`, and `pm` commands can print a failure while still
    /// exiting with code 0, so the output is inspected as well.
    @discardableResult
    public func executeAdbChecked(_ arguments: [String], action: String) async throws -> String {
        let res = try await executeAdbDetailed(arguments)
        try Self.throwIfFailed(res, action: action)
        return res.combinedOutput
    }

    static func throwIfFailed(_ res: ProcessExecutionResult, action: String) throws {
        let output = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = output.lowercased()
        let failedText = lower.contains("failure")
            || lower.contains("permission denied")
            || lower.contains("read-only file system")
            || lower.contains("no such file")
            || lower.contains("not found")
            || lower.contains("error:")
        if res.exitCode != 0 || (failedText && !output.isEmpty) {
            let code = res.exitCode != 0 ? res.exitCode : 1
            let message = output.isEmpty ? "\(action) failed on the device." : output
            throw NSError(
                domain: "ADBManager",
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }

    /// Execute an ADB command and capture binary data from stdout
    public func executeAdbBinary(_ arguments: [String]) async throws -> Data {
        guard let adb = resolveAdbPath() else {
            throw NSError(
                domain: "ADBManager",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "ADB not found. Please ensure Android SDK platform-tools is installed."]
            )
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let pipe = Pipe()
                let errorPipe = Pipe()

                process.executableURL = URL(fileURLWithPath: adb)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = errorPipe

                final class BinaryBox: @unchecked Sendable {
                    var data = Data()
                    var errData = Data()
                }
                let box = BinaryBox()
                let group = DispatchGroup()

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    box.data = pipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    box.errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                do {
                    try process.run()
                    group.wait()
                    process.waitUntilExit()

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: box.data)
                    } else {
                        let errString = String(data: box.errData, encoding: .utf8) ?? "Command failed with code \(process.terminationStatus)"
                        continuation.resume(throwing: NSError(
                            domain: "ADBManager",
                            code: Int(process.terminationStatus),
                            userInfo: [NSLocalizedDescriptionKey: errString]
                        ))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Scan for connected devices. Unauthorized and offline devices are included
    /// so the sidebar can explain what the user needs to do instead of silently
    /// showing an empty list.
    public func scanDevices() async -> [Device] {
        guard let output = try? await executeAdb(["devices", "-l"]) else {
            return []
        }

        var devices = Self.parseDeviceList(output)
        for index in devices.indices where devices[index].connectionState.isUsable {
            let serial = devices[index].id
            if let details = await fetchDeviceDetails(serial: serial) {
                devices[index].name = details.name
                devices[index].manufacturer = details.manufacturer
                devices[index].model = details.model
                devices[index].osVersion = details.osVersion
                devices[index].batteryLevel = details.batteryLevel
                devices[index].isCharging = details.isCharging
                devices[index].batteryTempCelsius = details.batteryTemp
                devices[index].storage = details.storage
                devices[index].hardware = details.hardware
                devices[index].software = details.software
            }
        }
        return devices
    }

    /// Parses the raw `adb devices -l` output. Kept pure so it can be unit tested.
    public static func parseDeviceList(_ output: String) -> [Device] {
        var devices: [Device] = []
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("List of devices") || trimmed.hasPrefix("*") {
                continue
            }

            let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }

            let serial = parts[0]
            let rawStatus = parts[1]
            let state = DeviceConnectionState(rawValue: rawStatus) ?? .unknown
            let connectionType: ConnectionType = serial.contains(":") ? .wifi : .usb

            var fallbackModel = "Android Device"
            var fallbackManufacturer = "Generic"
            for part in parts.dropFirst(2) {
                if part.hasPrefix("model:") {
                    fallbackModel = part.replacingOccurrences(of: "model:", with: "").replacingOccurrences(of: "_", with: " ")
                } else if part.hasPrefix("device:") {
                    fallbackManufacturer = part.replacingOccurrences(of: "device:", with: "").capitalized
                }
            }

            devices.append(Device(
                id: serial,
                name: fallbackModel,
                manufacturer: fallbackManufacturer,
                model: fallbackModel,
                platform: .android,
                connectionType: connectionType,
                osVersion: state.isUsable ? "Android" : state.guidance ?? "Not ready",
                isConnected: state.isUsable,
                connectionState: state
            ))
        }
        return devices
    }

    private struct FullDeviceDetails: Sendable {
        var name: String
        var manufacturer: String
        var model: String
        var osVersion: String
        var batteryLevel: Int
        var isCharging: Bool
        var batteryTemp: Double
        var storage: StorageInfo
        var hardware: DeviceHardwareSpecs
        var software: DeviceSoftwareSpecs
    }

    private func fetchDeviceDetails(serial: String) async -> FullDeviceDetails? {
        let cachedStatic = specsLock.withLock { specsCache[serial] }

        if let cached = cachedStatic {
            // Fast lightweight refresh for dynamic telemetry only. Static data
            // (model, CPU, display) never changes, but the Wi-Fi IP can change
            // when the phone joins another network, so refresh it periodically.
            let shouldRefreshIP = Date().timeIntervalSince(cached.ipFetchedAt) > 60
            let ipCommand = shouldRefreshIP ? #"echo "===IP==="; ip -4 addr show wlan0 2>/dev/null | grep "inet " | head -n 1"# : ""
            let script = """
            echo "===BATTERY==="; dumpsys battery 2>/dev/null; echo "===DF==="; df -k /sdcard 2>/dev/null || df /sdcard 2>/dev/null; echo "===MEM==="; cat /proc/meminfo 2>/dev/null | grep -E "MemAvailable"; \(ipCommand)
            """
            let raw = (try? await executeAdb(["-s", serial, "shell", "sh", "-c", script])) ?? ""
            let sections = parseOutputSections(raw)

            let (level, charging, temp, volt, tech) = parseBatterySection(sections["BATTERY"] ?? "")
            let storage = parseStorageSection(sections["DF"] ?? "")
            var hw = cached.hardware
            hw.batteryVoltageMv = volt
            if !tech.isEmpty { hw.batteryTech = tech }

            if let memLines = sections["MEM"] {
                for line in memLines.components(separatedBy: .newlines) {
                    if line.contains("MemAvailable:"), let kb = extractKilobytes(from: line) {
                        hw.availableRamBytes = kb * 1024
                    }
                }
            }

            var sw = cached.software
            var ipFetchedAt = cached.ipFetchedAt
            if shouldRefreshIP {
                let ip = Self.parseIPAddress(sections["IP"] ?? "")
                if !ip.isEmpty {
                    sw.ipAddress = ip
                }
                ipFetchedAt = Date()
            }

            let refreshed = CachedStaticSpecs(
                name: cached.name,
                manufacturer: cached.manufacturer,
                model: cached.model,
                osVersion: cached.osVersion,
                hardware: hw,
                software: sw,
                ipFetchedAt: ipFetchedAt
            )
            specsLock.withLock {
                specsCache[serial] = refreshed
            }

            return FullDeviceDetails(
                name: cached.name,
                manufacturer: cached.manufacturer,
                model: cached.model,
                osVersion: cached.osVersion,
                batteryLevel: level,
                isCharging: charging,
                batteryTemp: temp,
                storage: storage,
                hardware: hw,
                software: sw
            )
        }

        // First-time comprehensive query for full software & hardware specifications
        let compoundScript = """
        echo "===PROPS==="; getprop; echo "===MEM==="; cat /proc/meminfo 2>/dev/null; echo "===WM==="; wm size 2>/dev/null; wm density 2>/dev/null; echo "===BATTERY==="; dumpsys battery 2>/dev/null; echo "===DF==="; df -k /sdcard 2>/dev/null || df /sdcard 2>/dev/null; echo "===KERNEL==="; uname -r 2>/dev/null; echo "===IP==="; ip -4 addr show wlan0 2>/dev/null | grep "inet " | head -n 1; echo "===CORES==="; cat /sys/devices/system/cpu/present 2>/dev/null || nproc 2>/dev/null; echo "===SELINUX==="; getenforce 2>/dev/null
        """

        guard let rawOutput = try? await executeAdb(["-s", serial, "shell", "sh", "-c", compoundScript]) else {
            return nil
        }

        let sections = parseOutputSections(rawOutput)
        let props = parsePropsSection(sections["PROPS"] ?? "")

        // Determine true manufacturer & commercial marketing name
        var manufacturer = props["ro.product.manufacturer"] ?? props["ro.product.brand"] ?? "Generic"
        manufacturer = manufacturer.capitalized

        var marketingName = props["ro.product.marketname"] ?? ""
        if marketingName.isEmpty {
            marketingName = props["ro.product.model"] ?? "Android Device"
        }
        marketingName = marketingName.replacingOccurrences(of: "_", with: " ")

        let rawModel = props["ro.product.model"] ?? marketingName
        let osRelease = props["ro.build.version.release"] ?? ""
        let osVersion = osRelease.isEmpty ? "Android" : "Android \(osRelease)"
        let apiLevel = Int(props["ro.build.version.sdk"] ?? "0") ?? 0
        let securityPatch = props["ro.build.version.security_patch"] ?? ""
        let buildNumber = props["ro.build.display.id"] ?? props["ro.build.id"] ?? ""
        let cpuAbi = props["ro.product.cpu.abi"] ?? "arm64-v8a"

        // Determine friendly processor description
        let socModel = props["ro.soc.model"] ?? ""
        let socMfr = props["ro.soc.manufacturer"] ?? ""
        let board = props["ro.board.platform"] ?? ""
        let hardwareName = props["ro.hardware"] ?? ""

        var processor = "ARM Processor"
        if !socModel.isEmpty {
            if !socMfr.isEmpty && !socModel.lowercased().contains(socMfr.lowercased()) {
                processor = "\(socMfr.capitalized) \(socModel)"
            } else {
                processor = socModel
            }
        } else if !board.isEmpty {
            processor = board.uppercased()
        } else if !hardwareName.isEmpty {
            processor = hardwareName.capitalized
        }

        // Memory (RAM) parsing
        var totalRamBytes: Int64 = 0
        var availableRamBytes: Int64 = 0
        if let memStr = sections["MEM"] {
            for line in memStr.components(separatedBy: .newlines) {
                if line.contains("MemTotal:"), let kb = extractKilobytes(from: line) {
                    totalRamBytes = kb * 1024
                } else if line.contains("MemAvailable:"), let kb = extractKilobytes(from: line) {
                    availableRamBytes = kb * 1024
                }
            }
        }

        // Display (Resolution & DPI) parsing
        var displayResolution = ""
        var displayDensityDpi = 0
        if let wmStr = sections["WM"] {
            for line in wmStr.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.contains("size:") {
                    let parts = trimmed.components(separatedBy: ":")
                    if let res = parts.last?.trimmingCharacters(in: .whitespaces) {
                        displayResolution = res.replacingOccurrences(of: "x", with: " × ")
                    }
                } else if trimmed.contains("density:") {
                    let parts = trimmed.components(separatedBy: ":")
                    if let densStr = parts.last?.trimmingCharacters(in: .whitespaces) {
                        displayDensityDpi = Int(densStr) ?? 0
                    }
                }
            }
        }

        // CPU Core count
        var cpuCores = 8
        if let coresStr = sections["CORES"]?.trimmingCharacters(in: .whitespacesAndNewlines), !coresStr.isEmpty {
            if coresStr.contains("-"), let last = coresStr.components(separatedBy: "-").last, let maxIndex = Int(last) {
                cpuCores = maxIndex + 1
            } else if let num = Int(coresStr) {
                cpuCores = num
            }
        }

        // Battery parsing
        let (level, charging, temp, voltage, tech) = parseBatterySection(sections["BATTERY"] ?? "")

        // Storage parsing
        let storage = parseStorageSection(sections["DF"] ?? "")

        // Kernel & IP address
        let kernel = sections["KERNEL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ip = Self.parseIPAddress(sections["IP"] ?? "")
        let selinux = sections["SELINUX"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selinuxStatus = selinux.isEmpty ? "Unknown" : selinux

        let hwSpecs = DeviceHardwareSpecs(
            processor: processor,
            cpuArchitecture: cpuAbi,
            cpuCores: cpuCores,
            totalRamBytes: totalRamBytes,
            availableRamBytes: availableRamBytes,
            displayResolution: displayResolution,
            displayDensityDpi: displayDensityDpi,
            batteryVoltageMv: voltage,
            batteryTech: tech.isEmpty ? "Li-ion" : tech
        )

        let swSpecs = DeviceSoftwareSpecs(
            apiLevel: apiLevel,
            securityPatch: securityPatch,
            buildNumber: buildNumber,
            kernelVersion: kernel,
            ipAddress: ip,
            selinuxStatus: selinuxStatus
        )

        let cached = CachedStaticSpecs(
            name: marketingName,
            manufacturer: manufacturer,
            model: rawModel,
            osVersion: osVersion,
            hardware: hwSpecs,
            software: swSpecs,
            ipFetchedAt: Date()
        )

        specsLock.withLock {
            specsCache[serial] = cached
        }

        return FullDeviceDetails(
            name: marketingName,
            manufacturer: manufacturer,
            model: rawModel,
            osVersion: osVersion,
            batteryLevel: level,
            isCharging: charging,
            batteryTemp: temp,
            storage: storage,
            hardware: hwSpecs,
            software: swSpecs
        )
    }

    private func parseOutputSections(_ output: String) -> [String: String] {
        var sections: [String: String] = [:]
        var currentSection = ""
        var currentBuffer: [String] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("===") && trimmed.hasSuffix("===") {
                if !currentSection.isEmpty {
                    sections[currentSection] = currentBuffer.joined(separator: "\n")
                }
                currentSection = trimmed.replacingOccurrences(of: "=", with: "").trimmingCharacters(in: .whitespaces)
                currentBuffer.removeAll()
            } else {
                currentBuffer.append(line)
            }
        }
        if !currentSection.isEmpty {
            sections[currentSection] = currentBuffer.joined(separator: "\n")
        }
        return sections
    }

    private func parsePropsSection(_ raw: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let closingBracket = trimmed.firstIndex(of: "]") else { continue }
            let key = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closingBracket])
            if let secondOpening = trimmed[closingBracket...].firstIndex(of: "["),
               let secondClosing = trimmed[secondOpening...].firstIndex(of: "]") {
                let val = String(trimmed[trimmed.index(after: secondOpening)..<secondClosing])
                map[key] = val
            }
        }
        return map
    }

    static func parseIPAddress(_ raw: String) -> String {
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard let inetIndex = parts.firstIndex(of: "inet"),
              parts.indices.contains(inetIndex + 1) else { return "" }
        let candidate = parts[inetIndex + 1].components(separatedBy: "/").first ?? ""
        let octets = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4,
              octets.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else {
            return ""
        }
        return candidate
    }

    private func parseBatterySection(_ raw: String) -> (level: Int, isCharging: Bool, temp: Double, voltage: Int, tech: String) {
        var level = 100
        var charging = false
        var temp = 25.0
        var voltage = 0
        var tech = "Li-ion"

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("level:") {
                level = Int(trimmed.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? "100") ?? 100
            } else if trimmed.hasPrefix("status:") {
                let statusVal = Int(trimmed.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
                charging = (statusVal == 2 || statusVal == 5)
            } else if trimmed.hasPrefix("temperature:") {
                let rawTemp = Double(trimmed.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? "250") ?? 250
                temp = rawTemp / 10.0
            } else if trimmed.hasPrefix("voltage:") {
                voltage = Int(trimmed.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
            } else if trimmed.hasPrefix("technology:") {
                tech = trimmed.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? "Li-ion"
            }
        }
        return (level, charging, temp, voltage, tech)
    }

    private func parseStorageSection(_ raw: String) -> StorageInfo {
        var storage = StorageInfo()
        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let parts = line.split(whereSeparator: \.isWhitespace)
            let numericTokens = parts.compactMap { Int64($0) }
            // Typical df line has Total, Used, Available
            if numericTokens.count >= 2 {
                let total1k = numericTokens[0]
                let free1k = numericTokens.count >= 3 ? numericTokens[2] : numericTokens[1]
                if total1k > 1024 * 10 { // at least 10MB to avoid false matches
                    storage.totalBytes = total1k * 1024
                    storage.freeBytes = free1k * 1024
                    break
                }
            }
        }
        return storage
    }

    private func extractKilobytes(from line: String) -> Int64? {
        let parts = line.split(whereSeparator: \.isWhitespace)
        for part in parts {
            if let num = Int64(part) {
                return num
            }
        }
        return nil
    }

    /// List directory contents
    public func listDirectory(serial: String, path: String) async throws -> [DeviceFile] {
        let cleanPath = path.isEmpty ? "/sdcard" : path
        let res = try await executeAdbDetailed(["-s", serial, "shell", "ls", "-laL", cleanPath])
        if res.exitCode != 0 {
            let message = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(
                domain: "ADBManager",
                code: Int(res.exitCode),
                userInfo: [NSLocalizedDescriptionKey: message.isEmpty ? "Could not open \(cleanPath)" : message]
            )
        }
        let rawOutput = res.stdout
        var files: [DeviceFile] = []

        let lines = rawOutput.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("total ") { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 7 else { continue }

            let permissions = tokens[0]
            let isDir = permissions.hasPrefix("d")

            var filename = ""
            var size: Int64 = 0

            if tokens.count >= 8 {
                size = Int64(tokens[4]) ?? 0
                filename = tokens.dropFirst(7).joined(separator: " ")
            } else {
                filename = tokens.last ?? ""
            }

            if filename == "." || filename == ".." {
                continue
            }

            let fullPath = cleanPath.hasSuffix("/") ? "\(cleanPath)\(filename)" : "\(cleanPath)/\(filename)"

            var fileDate: Date? = nil
            if tokens.count >= 7 {
                let dateStr = "\(tokens[5]) \(tokens[6])"
                fileDate = Self.parseLsDate(dateStr)
            }

            let file = DeviceFile(
                name: filename,
                path: fullPath,
                isDirectory: isDir,
                sizeBytes: size,
                modifiedDate: fileDate,
                permissions: permissions
            )
            files.append(file)
        }

        return files.sorted {
            if $0.isDirectory != $1.isDirectory {
                return $0.isDirectory && !$1.isDirectory
            }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Query the size of a remote file or folder in bytes using du -sk
    public func getRemotePathSize(serial: String, path: String) async -> Int64 {
        let quoted = ShellQuoting.quote(path)
        guard let output = try? await executeAdb(["-s", serial, "shell", "du", "-sk", quoted]) else {
            return 0
        }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        if let first = parts.first, let kb = Int64(first) {
            return kb * 1024
        }
        return 0
    }

    /// Cancels the currently running legacy transfer process.
    public func cancelActiveTransfer() {
        activeProcessHolder.terminate()
    }

    /// Pull file from Android to local Mac path with realtime progress reporting
    public func pullFileWithProgress(
        serial: String,
        remotePath: String,
        localURL: URL,
        totalBytes: Int64,
        isDirectory: Bool = false,
        cancellation: TransferCancellationToken? = nil,
        onProgress: @escaping @Sendable (FileTransferProgress) -> Void
    ) async throws {
        try await withTaskCancellationHandler {
            try await self.runTransferWithPTY(
                arguments: ["-s", serial, "pull", remotePath, localURL.path],
                direction: .download,
                localURL: localURL,
                totalBytes: totalBytes,
                isDirectory: isDirectory,
                cancellation: cancellation,
                onProgress: onProgress
            )
        } onCancel: {
            if let cancellation {
                cancellation.cancel()
            } else {
                self.cancelActiveTransfer()
            }
        }
    }

    /// Push file from local Mac to Android path with realtime progress reporting
    public func pushFileWithProgress(
        serial: String,
        localURL: URL,
        remotePath: String,
        totalBytes: Int64,
        isDirectory: Bool = false,
        cancellation: TransferCancellationToken? = nil,
        onProgress: @escaping @Sendable (FileTransferProgress) -> Void
    ) async throws {
        try await withTaskCancellationHandler {
            try await self.runTransferWithPTY(
                arguments: ["-s", serial, "push", localURL.path, remotePath],
                direction: .upload,
                localURL: localURL,
                totalBytes: totalBytes,
                isDirectory: isDirectory,
                cancellation: cancellation,
                onProgress: onProgress
            )
        } onCancel: {
            if let cancellation {
                cancellation.cancel()
            } else {
                self.cancelActiveTransfer()
            }
        }
    }

    /// Pull file from Android to local Mac path (backward-compatible convenience)
    public func pullFile(serial: String, remotePath: String, localURL: URL) async throws {
        try await pullFileWithProgress(serial: serial, remotePath: remotePath, localURL: localURL, totalBytes: 0, onProgress: { _ in })
    }

    /// Push file from local Mac to Android path (backward-compatible convenience)
    public func pushFile(serial: String, localURL: URL, remotePath: String) async throws {
        try await pushFileWithProgress(serial: serial, localURL: localURL, remotePath: remotePath, totalBytes: 0, onProgress: { _ in })
    }

    // MARK: - Internal PTY Execution & Progress Engine

    private func runTransferWithPTY(
        arguments: [String],
        direction: TransferDirection,
        localURL: URL,
        totalBytes: Int64,
        isDirectory: Bool,
        cancellation: TransferCancellationToken?,
        onProgress: @escaping @Sendable (FileTransferProgress) -> Void
    ) async throws {
        guard let adb = resolveAdbPath() else {
            throw NSError(
                domain: "ADBManager",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "ADB not found. Please ensure Android SDK platform-tools is installed."]
            )
        }

        var master: Int32 = 0
        var slave: Int32 = 0
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            try await runTransferFallback(
                adb: adb,
                arguments: arguments,
                direction: direction,
                localURL: localURL,
                totalBytes: totalBytes,
                isDirectory: isDirectory,
                cancellation: cancellation,
                onProgress: onProgress
            )
            return
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: adb)
        proc.arguments = arguments
        proc.standardOutput = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        proc.standardError = FileHandle(fileDescriptor: slave, closeOnDealloc: false)

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        proc.environment = env

        if let cancellation {
            cancellation.bind(proc)
        } else {
            activeProcessHolder.set(proc)
        }

        defer {
            if let cancellation {
                cancellation.bind(nil)
            } else {
                activeProcessHolder.set(nil)
            }
            close(master)
        }

        do {
            try proc.run()
        } catch {
            close(slave)
            throw error
        }

        close(slave)

        let startTime = Date()
        let isPull = (direction == .download)

        struct SpeedSample {
            let time: Date
            let bytes: Int64
        }

        struct PTYState {
            var samples: [SpeedSample]
            var knownTotalBytes: Int64
            var lastReportedBytes: Int64
            var lastReportedPct: Double
            var finalSpeed: Double
            var finalBytes: Int64
            // Directory upload accounting (per-file percentages weighted by file size).
            var completedFileBytes: Int64
            var completedFileCount: Int
            var currentFileName: String?
            var currentFileTotalBytes: Int64
        }

        let transferLock = OSAllocatedUnfairLock(initialState: PTYState(
            samples: [SpeedSample(time: startTime, bytes: 0)],
            knownTotalBytes: totalBytes,
            lastReportedBytes: 0,
            lastReportedPct: 0.0,
            finalSpeed: 0,
            finalBytes: 0,
            completedFileBytes: 0,
            completedFileCount: 0,
            currentFileName: nil,
            currentFileTotalBytes: 0
        ))

        func computeSpeed(currentBytes: Int64) -> (speed: Double, eta: TimeInterval?) {
            transferLock.withLock { s in
                let now = Date()
                s.samples.append(SpeedSample(time: now, bytes: currentBytes))
                s.samples.removeAll { now.timeIntervalSince($0.time) > 1.2 }

                guard let first = s.samples.first, let last = s.samples.last, s.samples.count >= 2 else {
                    let totalElapsed = max(0.05, now.timeIntervalSince(startTime))
                    let avg = Double(currentBytes) / totalElapsed
                    return (avg, nil)
                }
                let timeDiff = last.time.timeIntervalSince(first.time)
                guard timeDiff > 0.05 else {
                    let totalElapsed = max(0.05, now.timeIntervalSince(startTime))
                    return (Double(currentBytes) / totalElapsed, nil)
                }
                let bytesDiff = max(0, last.bytes - first.bytes)
                let speed = Double(bytesDiff) / timeDiff

                var eta: TimeInterval? = nil
                if s.knownTotalBytes > currentBytes && speed > 0 {
                    eta = Double(s.knownTotalBytes - currentBytes) / speed
                }
                return (speed, eta)
            }
        }

        // Directory uploads report a percentage per file, so the local file sizes
        // are used to turn those per-file percentages into real overall bytes.
        let localFiles = Self.localFileSizes(at: localURL)
        let uploadFileSizes = isDirectory && !isPull ? localFiles.sizes : [:]
        let uploadFileCount = isDirectory && !isPull ? localFiles.count : 0

        let fileMonitorTimer: DispatchSourceTimer?
        if isPull {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(
                deadline: .now() + .milliseconds(isDirectory ? 350 : 60),
                repeating: .milliseconds(isDirectory ? 350 : 60)
            )
            timer.setEventHandler {
                let currentSize: Int64
                if isDirectory {
                    // Sum the destination tree so a folder transfer reports real
                    // overall bytes instead of the current single file's percent.
                    currentSize = Self.directorySize(at: localURL)
                } else {
                    var st = stat()
                    guard stat(localURL.path, &st) == 0 else { return }
                    currentSize = st.st_size
                }
                let update = transferLock.withLock { s -> (shouldReport: Bool, pct: Double?, total: Int64) in
                    guard currentSize > s.lastReportedBytes else { return (false, nil, 0) }
                    s.lastReportedBytes = currentSize
                    let rawPct = s.knownTotalBytes > 0 ? (Double(currentSize) / Double(s.knownTotalBytes)) * 100.0 : 0.0
                    let pct = s.knownTotalBytes > 0 ? min(100.0, max(s.lastReportedPct, rawPct)) : nil
                    if let p = pct { s.lastReportedPct = max(s.lastReportedPct, p) }
                    return (true, pct, s.knownTotalBytes)
                }

                if update.shouldReport {
                    let (speed, eta) = computeSpeed(currentBytes: currentSize)
                    onProgress(FileTransferProgress(
                        percentage: update.pct,
                        transferredBytes: currentSize,
                        totalBytes: update.total,
                        speedBytesPerSec: speed,
                        etaSeconds: eta
                    ))
                }
            }
            timer.resume()
            fileMonitorTimer = timer
        } else {
            fileMonitorTimer = nil
        }

        defer {
            fileMonitorTimer?.cancel()
        }

        let progressRegex = try NSRegularExpression(
            pattern: "\\[\\s*(\\d+)%\\](?:\\s+([^:\\r\\n]+?)(?::\\s*(\\d+)%)?)?",
            options: []
        )
        let summaryRegex = try NSRegularExpression(
            pattern: "\\b([0-9]+(?:\\.[0-9]+)?)\\s*([KMGT]?B/s)\\s*\\(\\s*(\\d+)\\s+bytes\\s+in\\s+([0-9]+(?:\\.[0-9]+)?)s\\)",
            options: [.caseInsensitive]
        )

        var lineBuffer = ""
        var errorLines: [String] = []
        var readBuf = [UInt8](repeating: 0, count: 4096)

        while true {
            let bytesRead = read(master, &readBuf, readBuf.count)
            if bytesRead <= 0 { break }

            guard let chunkStr = String(bytes: readBuf[0..<bytesRead], encoding: .utf8) else { continue }
            lineBuffer += chunkStr

            let parts = lineBuffer.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            if parts.count > 1 {
                for line in parts.dropLast() {
                    let clean = line
                        .replacingOccurrences(of: "\u{001B}[K", with: "")
                        .replacingOccurrences(of: "\u{001B}[?25l", with: "")
                        .replacingOccurrences(of: "\u{001B}[?25h", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    if clean.isEmpty { continue }

                    let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)

                    if let match = progressRegex.firstMatch(in: clean, options: [], range: range) {
                        let pctStr = (clean as NSString).substring(with: match.range(at: 1))
                        let rawPct = Double(pctStr) ?? 0.0

                        let currentSubfile: String?
                        if match.range(at: 2).location != NSNotFound {
                            let rawSub = (clean as NSString).substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                            currentSubfile = URL(fileURLWithPath: rawSub).lastPathComponent
                        } else {
                            currentSubfile = nil
                        }

                        if isDirectory && isPull {
                            // Folder downloads report a percentage for the current
                            // file only. The destination-tree timer owns overall
                            // progress, so just surface the current file name.
                            let snapshot = transferLock.withLock { s in
                                (bytes: s.lastReportedBytes, pct: s.lastReportedPct)
                            }
                            let (speed, eta) = computeSpeed(currentBytes: snapshot.bytes)
                            onProgress(FileTransferProgress(
                                percentage: snapshot.pct > 0 ? snapshot.pct : nil,
                                transferredBytes: snapshot.bytes,
                                totalBytes: totalBytes,
                                speedBytesPerSec: speed,
                                currentSubfile: currentSubfile,
                                etaSeconds: eta
                            ))
                            continue
                        }

                        let update = transferLock.withLock { s -> (currentTransferred: Int64, effectivePct: Double, total: Int64) in
                            if isDirectory && !isPull {
                                // adb reports a percentage for the current file only.
                                // Convert that into overall folder progress by adding
                                // the sizes of already finished files.
                                if currentSubfile != s.currentFileName {
                                    if s.currentFileName != nil {
                                        s.completedFileBytes += s.currentFileTotalBytes
                                        s.completedFileCount += 1
                                    }
                                    s.currentFileName = currentSubfile
                                    s.currentFileTotalBytes = currentSubfile.flatMap { uploadFileSizes[$0] } ?? 0
                                }

                                let currentFileBytes = Int64((Double(s.currentFileTotalBytes) * (rawPct / 100.0)).rounded())
                                var transferred = s.completedFileBytes + currentFileBytes
                                if s.knownTotalBytes > 0 {
                                    transferred = min(s.knownTotalBytes, transferred)
                                }

                                var computedPct: Double
                                if s.knownTotalBytes > 0 {
                                    computedPct = (Double(transferred) / Double(s.knownTotalBytes)) * 100.0
                                } else if uploadFileCount > 0 {
                                    let filesDone = Double(s.completedFileCount) + (rawPct / 100.0)
                                    computedPct = (filesDone / Double(uploadFileCount)) * 100.0
                                } else {
                                    computedPct = rawPct
                                }

                                let effectivePct = min(100.0, max(s.lastReportedPct, computedPct))
                                s.lastReportedPct = effectivePct
                                s.lastReportedBytes = max(s.lastReportedBytes, transferred)
                                return (s.lastReportedBytes, effectivePct, s.knownTotalBytes)
                            }

                            let transferredFromPct = (s.knownTotalBytes > 0) ? Int64((Double(s.knownTotalBytes) * (rawPct / 100.0)).rounded()) : 0
                            let currentTransferred = max(s.lastReportedBytes, transferredFromPct)
                            s.lastReportedBytes = currentTransferred

                            let computedPct = (s.knownTotalBytes > 0) ? min(100.0, (Double(currentTransferred) / Double(s.knownTotalBytes)) * 100.0) : rawPct
                            let effectivePct = min(100.0, max(s.lastReportedPct, max(rawPct, computedPct)))
                            s.lastReportedPct = effectivePct
                            return (currentTransferred, effectivePct, s.knownTotalBytes)
                        }

                        let (speed, eta) = computeSpeed(currentBytes: update.currentTransferred)

                        onProgress(FileTransferProgress(
                            percentage: update.effectivePct,
                            transferredBytes: update.currentTransferred,
                            totalBytes: update.total,
                            speedBytesPerSec: speed,
                            currentSubfile: currentSubfile,
                            etaSeconds: eta
                        ))
                    } else if let match = summaryRegex.firstMatch(in: clean, options: [], range: range) {
                        let speedValStr = (clean as NSString).substring(with: match.range(at: 1))
                        let speedUnit = (clean as NSString).substring(with: match.range(at: 2)).uppercased()
                        let bytesValStr = (clean as NSString).substring(with: match.range(at: 3))

                        var mult: Double = 1.0
                        if speedUnit.hasPrefix("K") { mult = 1024 }
                        else if speedUnit.hasPrefix("M") { mult = 1024 * 1024 }
                        else if speedUnit.hasPrefix("G") { mult = 1024 * 1024 * 1024 }

                        let parsedSpeed = (Double(speedValStr) ?? 0) * mult
                        let parsedBytes = Int64(bytesValStr) ?? 0

                        transferLock.withLock { s in
                            s.finalSpeed = parsedSpeed
                            s.finalBytes = parsedBytes
                            if s.knownTotalBytes == 0 {
                                s.knownTotalBytes = parsedBytes
                            }
                        }
                    } else if clean.lowercased().contains("error") || clean.lowercased().contains("failed") || clean.lowercased().contains("cannot") {
                        errorLines.append(clean)
                    }
                }
                lineBuffer = parts.last ?? ""
            }
        }

        proc.waitUntilExit()

        fileMonitorTimer?.cancel()

        if Task.isCancelled
            || (cancellation?.wasCancelled ?? activeProcessHolder.wasCancelled)
            || proc.terminationStatus == 15 {
            throw CancellationError()
        }

        if proc.terminationStatus != 0 {
            let errDetail = errorLines.joined(separator: "\n")
            let msg = errDetail.isEmpty ? "Transfer failed with code \(proc.terminationStatus)" : errDetail
            throw NSError(
                domain: "ADBManager",
                code: Int(proc.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
        }

        let summary = transferLock.withLock { s -> (total: Int64, speed: Double) in
            let total = s.knownTotalBytes > 0 ? s.knownTotalBytes : max(s.finalBytes, s.lastReportedBytes)
            let speed = s.finalSpeed > 0 ? s.finalSpeed : (Double(total) / max(0.1, Date().timeIntervalSince(startTime)))
            return (total, speed)
        }

        onProgress(FileTransferProgress(
            percentage: 100.0,
            transferredBytes: summary.total,
            totalBytes: summary.total,
            speedBytesPerSec: summary.speed,
            currentSubfile: nil,
            etaSeconds: 0
        ))
    }

    /// Sums the bytes of every regular file inside a local directory. Used to
    /// report true overall progress for folder downloads.
    static func directorySize(at url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// Maps each file name inside a local directory to its byte size.
    static func localFileSizes(at url: URL) -> (sizes: [String: Int64], count: Int) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else { return ([:], 0) }
        var sizes: [String: Int64] = [:]
        var count = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            sizes[fileURL.lastPathComponent] = Int64(values.fileSize ?? 0)
            count += 1
        }
        return (sizes, count)
    }

    private func runTransferFallback(
        adb: String,
        arguments: [String],
        direction: TransferDirection,
        localURL: URL,
        totalBytes: Int64,
        isDirectory: Bool,
        cancellation: TransferCancellationToken?,
        onProgress: @escaping @Sendable (FileTransferProgress) -> Void
    ) async throws {
        let process = Process()
        let pipe = Pipe()
        let errPipe = Pipe()

        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = errPipe

        if let cancellation {
            cancellation.bind(process)
        } else {
            activeProcessHolder.set(process)
        }

        defer {
            if let cancellation {
                cancellation.bind(nil)
            } else {
                activeProcessHolder.set(nil)
            }
        }

        let startTime = Date()
        let isPull = (direction == .download)
        var lastBytes: Int64 = 0

        let fileTimer: DispatchSourceTimer?
        if isPull {
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
            timer.schedule(deadline: .now() + .milliseconds(80), repeating: .milliseconds(80))
            timer.setEventHandler {
                let current: Int64
                if isDirectory {
                    current = Self.directorySize(at: localURL)
                } else {
                    var st = stat()
                    guard stat(localURL.path, &st) == 0 else { return }
                    current = st.st_size
                }
                if current > lastBytes {
                    lastBytes = current
                    let elapsed = max(0.05, Date().timeIntervalSince(startTime))
                    let speed = Double(current) / elapsed
                    let eta = (totalBytes > current && speed > 0) ? Double(totalBytes - current) / speed : nil
                    let pct = totalBytes > 0 ? min(100.0, (Double(current) / Double(totalBytes)) * 100.0) : nil
                    onProgress(FileTransferProgress(
                        percentage: pct,
                        transferredBytes: current,
                        totalBytes: totalBytes,
                        speedBytesPerSec: speed,
                        etaSeconds: eta
                    ))
                }
            }
            timer.resume()
            fileTimer = timer
        } else {
            fileTimer = nil
        }

        defer {
            fileTimer?.cancel()
        }

        let outTask = Task.detached {
            pipe.fileHandleForReading.readDataToEndOfFile()
        }
        let errTask = Task.detached {
            errPipe.fileHandleForReading.readDataToEndOfFile()
        }

        try process.run()
        process.waitUntilExit()

        _ = await outTask.value
        let errData = await errTask.value

        fileTimer?.cancel()

        if Task.isCancelled
            || (cancellation?.wasCancelled ?? activeProcessHolder.wasCancelled)
            || process.terminationStatus == 15 {
            throw CancellationError()
        }

        if process.terminationStatus != 0 {
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw NSError(
                domain: "ADBManager",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errMsg.isEmpty ? "Transfer failed" : errMsg]
            )
        }

        let finalBytes = isDirectory ? Self.directorySize(at: localURL) : totalBytes
        let reportedTotal = totalBytes > 0 ? totalBytes : finalBytes
        let elapsed = max(0.1, Date().timeIntervalSince(startTime))
        let finalSpeed = Double(reportedTotal) / elapsed
        onProgress(FileTransferProgress(
            percentage: 100.0,
            transferredBytes: reportedTotal,
            totalBytes: reportedTotal,
            speedBytesPerSec: finalSpeed,
            etaSeconds: 0
        ))
    }

    /// Delete file or directory on device
    public func delete(serial: String, remotePath: String) async throws {
        let quoted = ShellQuoting.quote(remotePath)
        try await executeAdbChecked(["-s", serial, "shell", "rm", "-rf", quoted], action: "Delete")
    }

    /// Delete multiple files or directories on device in batches
    public func deleteMultiple(serial: String, remotePaths: [String]) async throws {
        guard !remotePaths.isEmpty else { return }
        let chunkSize = 50
        for chunk in stride(from: 0, to: remotePaths.count, by: chunkSize) {
            let slice = Array(remotePaths[chunk..<min(chunk + chunkSize, remotePaths.count)])
            let quotedSlice = slice.map { ShellQuoting.quote($0) }
            var args = ["-s", serial, "shell", "rm", "-rf"]
            args.append(contentsOf: quotedSlice)
            try await executeAdbChecked(args, action: "Delete")
        }
    }

    /// Create new folder
    public func createDirectory(serial: String, remotePath: String) async throws {
        let quoted = ShellQuoting.quote(remotePath)
        try await executeAdbChecked(["-s", serial, "shell", "mkdir", "-p", quoted], action: "Create folder")
    }

    /// Rename or move file / directory on device
    public func renamePath(serial: String, oldPath: String, newName: String) async throws {
        let parent = (oldPath as NSString).deletingLastPathComponent
        let cleanNewName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let invalidCharacters = CharacterSet.controlCharacters
        guard !cleanNewName.isEmpty,
              !cleanNewName.contains("/"),
              cleanNewName != ".",
              cleanNewName != "..",
              cleanNewName.rangeOfCharacter(from: invalidCharacters) == nil else {
            throw NSError(domain: "ADBManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid file name."])
        }
        let newPath = parent == "/" ? "/\(cleanNewName)" : "\(parent)/\(cleanNewName)"
        let quotedOld = ShellQuoting.quote(oldPath)
        let quotedNew = ShellQuoting.quote(newPath)
        let res = try await executeAdbDetailed(["-s", serial, "shell", "mv", quotedOld, quotedNew])
        try Self.throwIfFailed(res, action: "Rename")
    }

    /// Deep search across Android storage
    public func searchFiles(serial: String, basePath: String, query: String, maxResults: Int = 80) async throws -> [DeviceFile] {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return [] }
        let target = basePath.isEmpty ? "/sdcard" : basePath
        let quotedTarget = ShellQuoting.quote(target)
        let safeQuery = cleanQuery.replacingOccurrences(of: "'", with: "")

        let script = """
        find \(quotedTarget) -maxdepth 5 -iname '*\(safeQuery)*' 2>/dev/null | head -n \(maxResults) | while IFS= read -r f; do
            [ -e "$f" ] && ls -ld "$f" 2>/dev/null
        done
        """
        let raw = try await executeAdb(["-s", serial, "shell", "sh", "-c", script])
        var results: [DeviceFile] = []
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 6 else { continue }

            let permissions = tokens[0]
            let isDir = permissions.hasPrefix("d")
            var sizeBytes: Int64 = 0
            if !isDir && tokens.count >= 5 {
                sizeBytes = Int64(tokens[4]) ?? 0
            }

            var filePath = ""
            if let pathIndex = tokens.enumerated().first(where: { $0.offset >= 5 && $0.element.hasPrefix("/") })?.offset {
                filePath = tokens.dropFirst(pathIndex).joined(separator: " ")
            } else if tokens.count >= 7 {
                filePath = tokens.dropFirst(6).joined(separator: " ")
            }

            if !filePath.isEmpty {
                let name = (filePath as NSString).lastPathComponent
                results.append(DeviceFile(
                    name: name,
                    path: filePath,
                    isDirectory: isDir,
                    sizeBytes: sizeBytes,
                    modifiedDate: nil,
                    permissions: permissions
                ))
            }
        }
        return results
    }

    /// Scan and fetch media files (photos, videos) from device storage
    public func fetchMediaFiles(serial: String, source: MediaSource) async throws -> [PhotoItem] {
        let searchRoots = source.searchPaths
        let quotedDirs = searchRoots.map { ShellQuoting.quote($0) }.joined(separator: " ")

        let script = """
        for dir in \(quotedDirs); do
            if [ -d "$dir" ]; then
                find "$dir" -maxdepth 3 -type f \\( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.png" -o -iname "*.webp" -o -iname "*.heic" -o -iname "*.mp4" -o -iname "*.mov" \\) 2>/dev/null
            fi
        done | head -n 500 | while IFS= read -r f; do
            [ -f "$f" ] && stat -c "%s %Y %n" "$f" 2>/dev/null || ls -ld "$f" 2>/dev/null
        done
        """

        let raw = try await executeAdb(["-s", serial, "shell", script])
        var items: [PhotoItem] = []
        var seenPaths = Set<String>()

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 3 else { continue }

            var size: Int64 = 0
            var timestamp: TimeInterval = 0
            var path = ""

            // stat format: "%s %Y %n"
            if let parsedSize = Int64(tokens[0]), let parsedTime = TimeInterval(tokens[1]) {
                size = parsedSize
                timestamp = parsedTime
                path = tokens.dropFirst(2).joined(separator: " ")
            } else if tokens.count >= 6 {
                // Fallback to ls -ld format
                size = Int64(tokens[4]) ?? 0
                if let pIdx = tokens.enumerated().first(where: { $0.offset >= 5 && $0.element.hasPrefix("/") })?.offset {
                    path = tokens.dropFirst(pIdx).joined(separator: " ")
                }
            }

            guard !path.isEmpty, !seenPaths.contains(path) else { continue }
            seenPaths.insert(path)

            let filename = (path as NSString).lastPathComponent
            let ext = (path as NSString).pathExtension.lowercased()
            let isVideo = ["mp4", "mov", "mkv", "3gp"].contains(ext)
            let date = timestamp > 0 ? Date(timeIntervalSince1970: timestamp) : Date()

            items.append(PhotoItem(
                name: filename,
                path: path,
                sizeBytes: size,
                dateModified: date,
                isVideo: isVideo
            ))
        }

        return items.sorted { $0.dateModified > $1.dateModified }
    }

    /// Fetch raw bytes for a media file (for thumbnail rendering)
    public func fetchMediaThumbnailData(serial: String, remotePath: String) async throws -> Data {
        let quoted = ShellQuoting.quote(remotePath)
        return try await executeAdbBinary(["-s", serial, "exec-out", "cat", quoted])
    }

    /// Parse known Android Package Manager installation errors into user-friendly guidance
    public static func parseInstallFailure(output: String) -> String {
        if output.contains("INSTALL_GRANT_RUNTIME_PERMISSIONS") || output.contains("SecurityException") {
            return "Security restriction: Installation blocked by device security policy. Ensure 'Install via USB' is enabled in Developer Options on your phone."
        }

        let regex = try? NSRegularExpression(pattern: "Failure\\s*\\[([A-Z_0-9]+)(?::\\s*([^\\]]+))?\\]", options: [.caseInsensitive])
        if let match = regex?.firstMatch(in: output, range: NSRange(output.startIndex..<output.endIndex, in: output)) {
            let code = (output as NSString).substring(with: match.range(at: 1))
            let detail = match.range(at: 2).location != NSNotFound ? (output as NSString).substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces) : ""
            switch code {
            case "INSTALL_FAILED_UPDATE_INCOMPATIBLE":
                return "Signature mismatch: Existing app signatures do not match the new APK. Please uninstall the previous version from your device first."
            case "INSTALL_FAILED_VERSION_DOWNGRADE":
                return "Version downgrade rejected: A newer version of this app is already installed on the phone."
            case "INSTALL_FAILED_INSUFFICIENT_STORAGE":
                return "Insufficient storage: Free up disk space on the phone to install this APK."
            case "INSTALL_FAILED_NO_MATCHING_ABIS":
                return "Architecture mismatch: This APK is not compatible with your device's CPU architecture."
            case "INSTALL_FAILED_USER_RESTRICTED":
                return "Installation blocked: Please enable 'Install via USB' in Android Developer Options on your phone."
            case "INSTALL_FAILED_TEST_ONLY":
                return "Test-only build: This APK requires test package installation permissions."
            case "INSTALL_FAILED_DEPRECATED_SDK_VERSION":
                return "Deprecated target SDK: This app is too old for Android 14+."
            case "INSTALL_FAILED_ALREADY_EXISTS":
                return "Package already exists on device."
            default:
                return !detail.isEmpty ? "\(code): \(detail)" : code
            }
        }
        if !output.isEmpty {
            return output
        }
        return "Installation failed (unknown error)"
    }

    /// Install APK with flags -r (reinstall), -d (downgrade), -t (test-only)
    public func installApk(serial: String, apkURL: URL) async throws -> String {
        guard FileManager.default.fileExists(atPath: apkURL.path) else {
            throw NSError(
                domain: "ADBManager",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "APK file not found at: \(apkURL.lastPathComponent)"]
            )
        }

        let res = try await executeAdbDetailed(["-s", serial, "install", "-r", "-d", "-t", apkURL.path])
        let output = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        if output.contains("Failure [") || res.exitCode != 0 {
            let reason = Self.parseInstallFailure(output: output)
            throw NSError(
                domain: "ADBManager",
                code: Int(res.exitCode != 0 ? res.exitCode : 1),
                userInfo: [NSLocalizedDescriptionKey: reason]
            )
        }

        return output.isEmpty ? "Success" : output
    }

    /// Install APK located directly on device storage
    public func installApkOnDevice(serial: String, remotePath: String) async throws -> String {
        let quoted = ShellQuoting.quote(remotePath)
        let res = try await executeAdbDetailed(["-s", serial, "shell", "pm", "install", "-r", "-d", "-t", quoted])
        let output = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)

        if output.contains("Failure [") || res.exitCode != 0 {
            let reason = Self.parseInstallFailure(output: output)
            throw NSError(
                domain: "ADBManager",
                code: Int(res.exitCode != 0 ? res.exitCode : 1),
                userInfo: [NSLocalizedDescriptionKey: reason]
            )
        }

        return output.isEmpty ? "Success" : output
    }

    /// List 3rd party installed apps (legacy convenience)
    public func listInstalledPackages(serial: String) async throws -> [String] {
        let output = try await executeAdb(["-s", serial, "shell", "pm", "list", "packages", "-3"])
        return output.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .sorted()
    }

    /// Production App Manager: Fetch rich application list with filters
    public func listApps(serial: String, filter: AppFilterType) async throws -> [AppInfo] {
        var args = ["-s", serial, "shell", "pm", "list", "packages", "-f"]
        switch filter {
        case .thirdParty:
            args.append("-3")
        case .system:
            args.append("-s")
        case .disabled:
            args.append("-d")
        case .all:
            break
        }

        async let rawList = executeAdb(args)
        async let disabledRaw = executeAdb(["-s", serial, "shell", "pm", "list", "packages", "-d"])

        let output = try await rawList
        let disabledOutput = try await disabledRaw

        var disabledSet = Set<String>()
        for dLine in disabledOutput.components(separatedBy: .newlines) {
            let clean = dLine.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces)
            if !clean.isEmpty {
                disabledSet.insert(clean)
            }
        }

        var apps: [AppInfo] = []
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("package:") else { continue }
            let content = String(trimmed.dropFirst("package:".count))

            // Format: /data/app/~~.../base.apk=com.example.app
            guard let eqIdx = content.lastIndex(of: "=") else { continue }
            let apkPath = String(content[..<eqIdx])
            let pkg = String(content[content.index(after: eqIdx)...])

            let isSystem = apkPath.hasPrefix("/system") || apkPath.hasPrefix("/product") || apkPath.hasPrefix("/vendor") || apkPath.hasPrefix("/apex")
            let isEnabled = !disabledSet.contains(pkg)

            apps.append(AppInfo(
                packageName: pkg,
                apkPath: apkPath,
                isSystemApp: isSystem,
                isEnabled: isEnabled
            ))
        }

        return apps.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    /// Launch app on phone screen
    @discardableResult
    public func launchApp(serial: String, packageName: String) async throws -> String {
        return try await executeAdbChecked(
            ["-s", serial, "shell", "monkey", "-p", packageName, "-c", "android.intent.category.LAUNCHER", "1"],
            action: "Launch app"
        )
    }

    /// Force stop application
    public func forceStopApp(serial: String, packageName: String) async throws {
        try await executeAdbChecked(["-s", serial, "shell", "am", "force-stop", packageName], action: "Force stop app")
    }

    /// Clear application data / cache
    @discardableResult
    public func clearAppData(serial: String, packageName: String) async throws -> String {
        return try await executeAdbChecked(["-s", serial, "shell", "pm", "clear", packageName], action: "Clear app data")
    }

    /// Enable or disable app (freeze/unfreeze)
    @discardableResult
    public func setAppEnabled(serial: String, packageName: String, enable: Bool) async throws -> String {
        if enable {
            return try await executeAdbChecked(["-s", serial, "shell", "pm", "enable", packageName], action: "Enable app")
        } else {
            return try await executeAdbChecked(["-s", serial, "shell", "pm", "disable-user", "--user", "0", packageName], action: "Disable app")
        }
    }

    /// Fetch detailed package metadata via dumpsys
    public func fetchAppDetails(serial: String, packageName: String) async -> AppDetailedInfo {
        var details = AppDetailedInfo(packageName: packageName)
        guard let output = try? await executeAdb(["-s", serial, "shell", "dumpsys", "package", packageName]) else {
            return details
        }

        var isCollectingPermissions = false
        var permissions: [String] = []

        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("versionName=") {
                details.versionName = trimmed.replacingOccurrences(of: "versionName=", with: "")
            } else if trimmed.hasPrefix("versionCode=") {
                let parts = trimmed.components(separatedBy: " ")
                details.versionCode = parts.first?.replacingOccurrences(of: "versionCode=", with: "") ?? ""
                for part in parts {
                    if part.hasPrefix("targetSdk=") {
                        details.targetSdk = part.replacingOccurrences(of: "targetSdk=", with: "")
                    } else if part.hasPrefix("minSdk=") {
                        details.minSdk = part.replacingOccurrences(of: "minSdk=", with: "")
                    }
                }
            } else if trimmed.hasPrefix("firstInstallTime=") {
                details.firstInstallTime = trimmed.replacingOccurrences(of: "firstInstallTime=", with: "")
            } else if trimmed.hasPrefix("lastUpdateTime=") {
                details.lastUpdateTime = trimmed.replacingOccurrences(of: "lastUpdateTime=", with: "")
            } else if trimmed.hasPrefix("codePath=") {
                details.apkPath = trimmed.replacingOccurrences(of: "codePath=", with: "")
            } else if trimmed.hasPrefix("requested permissions:") {
                isCollectingPermissions = true
            } else if isCollectingPermissions {
                if trimmed.hasPrefix("android.permission.") {
                    let permName = trimmed.replacingOccurrences(of: "android.permission.", with: "")
                    if !permissions.contains(permName) {
                        permissions.append(permName)
                    }
                } else if !trimmed.isEmpty && !trimmed.contains("permission") {
                    isCollectingPermissions = false
                }
            }
        }

        details.permissions = permissions.sorted()
        return details
    }

    // MARK: - Production Storage Lens Scanners

    /// Scans directory breakdown with percentage calculation (folders only)
    public func scanDirectoryBreakdown(serial: String, path: String) async throws -> [StorageFolderItem] {
        let cleanPath = path.isEmpty ? "/sdcard" : path
        let quoted = ShellQuoting.quote(cleanPath)
        // Resolve symlink so toybox du properly scans internal storage and filter directories only
        let script = """
        target=\(quoted)
        if [ -L "$target" ]; then
            resolved="$(readlink -f "$target" 2>/dev/null)"
            [ -n "$resolved" ] && target="$resolved"
        fi
        for item in "$target"/* "$target"/.[!.]*; do
            if [ -d "$item" ]; then
                du -sk "$item" 2>/dev/null
            fi
        done
        """
        let raw = try await executeAdb(["-s", serial, "shell", "sh", "-c", script])
        var list: [StorageFolderItem] = []

        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, let kb = Int64(parts[0]) else { continue }
            let itemPath = parts.dropFirst().joined(separator: " ")
            let name = (itemPath as NSString).lastPathComponent

            if name.isEmpty || name == "." || name == ".." {
                continue
            }
            list.append(StorageFolderItem(name: name, path: itemPath, sizeBytes: kb * 1024))
        }

        let totalBytes = list.reduce(0) { $0 + $1.sizeBytes }
        for i in list.indices {
            if totalBytes > 0 {
                list[i].percentageOfParent = Double(list[i].sizeBytes) / Double(totalBytes)
            }
        }

        return list.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Scans largest files on device (> minMB threshold) up to depth 7
    public func scanLargeFiles(serial: String, path: String, minMB: Int) async throws -> [StorageLargeFile] {
        let cleanPath = path.isEmpty ? "/sdcard" : path
        let quoted = ShellQuoting.quote(cleanPath)
        let script = """
        target=\(quoted)
        if [ -L "$target" ]; then
            resolved="$(readlink -f "$target" 2>/dev/null)"
            [ -n "$resolved" ] && target="$resolved"
        fi
        find "$target" -maxdepth 7 -type f -size +\(minMB)M 2>/dev/null | while IFS= read -r f; do
            [ -n "$f" ] && ls -ld "$f" 2>/dev/null
        done
        """
        let raw = try await executeAdb(["-s", serial, "shell", "sh", "-c", script])
        var files: [StorageLargeFile] = []
        let lines = raw.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count >= 6 else { continue }

            var size: Int64 = 0
            var filePath = ""

            // tokens[4] is the size in bytes in ls -ld output
            if tokens.count >= 5 {
                size = Int64(tokens[4]) ?? 0
            }

            // Find where the file path starts (first token with index >= 5 starting with /)
            if let pathIndex = tokens.enumerated().first(where: { $0.offset >= 5 && $0.element.hasPrefix("/") })?.offset {
                filePath = tokens.dropFirst(pathIndex).joined(separator: " ")
            } else if tokens.count >= 7 {
                filePath = tokens.dropFirst(6).joined(separator: " ")
            }

            if !filePath.isEmpty && size > 0 {
                let name = (filePath as NSString).lastPathComponent
                files.append(StorageLargeFile(name: name, path: filePath, sizeBytes: size))
            }
        }
        return files.sorted { $0.sizeBytes > $1.sizeBytes }
    }

    /// Pair via Wi-Fi ADB (Android 11+)
    public func pairWireless(host: String, port: Int, code: String) async throws -> String {
        return try await executeAdb(["pair", "\(host):\(port)", code])
    }

    /// Connect via Wi-Fi ADB
    public func connectWireless(host: String, port: Int) async throws -> String {
        return try await executeAdb(["connect", "\(host):\(port)"])
    }

    /// Disconnect a wireless ADB device
    public func disconnectWireless(host: String, port: Int) async throws -> String {
        return try await executeAdb(["disconnect", "\(host):\(port)"])
    }

    // MARK: - Device Screenshots & Tools

    /// Captures a full-resolution screenshot from the connected device
    public func takeScreenshot(serial: String) async throws -> NSImage {
        // Fast path: exec-out screencap -p streams raw PNG bytes to stdout
        do {
            let data = try await executeAdbBinary(["-s", serial, "exec-out", "screencap", "-p"])
            if data.count > 8,
               data[0] == 0x89, data[1] == 0x50, data[2] == 0x4E, data[3] == 0x47,
               let image = NSImage(data: data) {
                return image
            }
        } catch {
            // exec-out may not be supported or failed; fall back to file transfer
        }

        // Fallback: save to device storage, pull to temp local file, and load
        let remotePath = "/sdcard/.droidsync_screencap_\(Int(Date().timeIntervalSince1970)).png"
        _ = try await executeAdb(["-s", serial, "shell", "screencap", "-p", remotePath])

        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("screencap_\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
            Task { [weak self] in
                _ = try? await self?.executeAdb(["-s", serial, "shell", "rm", "-f", remotePath])
            }
        }

        try await pullFile(serial: serial, remotePath: remotePath, localURL: tempURL)
        guard let data = try? Data(contentsOf: tempURL), let image = NSImage(data: data) else {
            throw NSError(domain: "ADBManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to decode screenshot image from device."])
        }
        return image
    }

    // MARK: - Power & Device Controls

    public enum RebootMode: String, CaseIterable, Identifiable, Sendable {
        case normal = "Reboot System"
        case recovery = "Recovery Mode"
        case bootloader = "Bootloader / Fastboot"

        public var id: String { rawValue }

        public var icon: String {
            switch self {
            case .normal: return "arrow.clockwise"
            case .recovery: return "wrench.and.screwdriver"
            case .bootloader: return "terminal"
            }
        }
    }

    /// Reboots the connected Android device
    @discardableResult
    public func rebootDevice(serial: String, mode: RebootMode) async throws -> String {
        let args: [String]
        switch mode {
        case .normal:
            args = ["-s", serial, "reboot"]
        case .recovery:
            args = ["-s", serial, "reboot", "recovery"]
        case .bootloader:
            args = ["-s", serial, "reboot", "bootloader"]
        }
        return try await executeAdbChecked(args, action: "Reboot")
    }

    /// Sends a hardware keyevent to the device
    public func sendKeyEvent(serial: String, keyCode: Int) async throws {
        try await executeAdbChecked(["-s", serial, "shell", "input", "keyevent", "\(keyCode)"], action: "Send key event")
    }

    /// Toggles screen lock/wake (KEYCODE_POWER = 26)
    public func toggleScreenLock(serial: String) async throws {
        try await sendKeyEvent(serial: serial, keyCode: 26)
    }

    public enum VolumeAction: Sendable {
        case up, down, mute
    }

    /// Adjusts device volume
    public func changeVolume(serial: String, action: VolumeAction) async throws {
        switch action {
        case .up:
            try await sendKeyEvent(serial: serial, keyCode: 24) // KEYCODE_VOLUME_UP
        case .down:
            try await sendKeyEvent(serial: serial, keyCode: 25) // KEYCODE_VOLUME_DOWN
        case .mute:
            try await sendKeyEvent(serial: serial, keyCode: 164) // KEYCODE_VOLUME_MUTE
        }
    }

    // MARK: - Clipboard & Text Input

    /// Sends text directly into active input on the Android device
    public func sendTextToDevice(serial: String, text: String) async throws {
        guard !text.isEmpty else { return }
        var escaped = ""
        for char in text {
            if char == " " {
                escaped.append("%s")
            } else if char == "\n" {
                if !escaped.isEmpty {
                    _ = try await executeAdb(["-s", serial, "shell", "input", "text", escaped])
                    escaped = ""
                }
                _ = try await executeAdb(["-s", serial, "shell", "input", "keyevent", "66"])
            } else if "\\\"'$`&|;()<>\t*?#~=[]{}".contains(char) {
                escaped.append("\\\(char)")
            } else {
                escaped.append(char)
            }
        }
        if !escaped.isEmpty {
            _ = try await executeAdb(["-s", serial, "shell", "input", "text", escaped])
        }
    }

    // MARK: - Screen Recording

    public final class ScreenRecordingSession: @unchecked Sendable {
        public let serial: String
        public let remotePath: String
        fileprivate let process: Process
        fileprivate let startTime: Date

        fileprivate init(serial: String, remotePath: String, process: Process) {
            self.serial = serial
            self.remotePath = remotePath
            self.process = process
            self.startTime = Date()
        }

        public var durationSeconds: Int {
            Int(Date().timeIntervalSince(startTime))
        }

        public var isRunning: Bool {
            process.isRunning
        }
    }

    /// Starts recording the device screen asynchronously
    public func startScreenRecording(serial: String) async throws -> ScreenRecordingSession {
        guard let adb = resolveAdbPath() else {
            throw NSError(domain: "ADBManager", code: 404, userInfo: [NSLocalizedDescriptionKey: "ADB executable not found."])
        }
        let remotePath = "/sdcard/droidsync_record_\(Int(Date().timeIntervalSince1970)).mp4"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = ["-s", serial, "shell", "screenrecord", "--time-limit", "180", remotePath]

        try process.run()
        return ScreenRecordingSession(serial: serial, remotePath: remotePath, process: process)
    }

    /// Stops recording the screen, pulls the video file to destinationURL, and deletes remote file
    public func stopScreenRecording(session: ScreenRecordingSession, destinationURL: URL) async throws {
        if session.process.isRunning {
            kill(session.process.processIdentifier, SIGINT)
            for _ in 0..<30 {
                if !session.process.isRunning { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if session.process.isRunning {
                session.process.terminate()
            }
        }

        try await pullFile(serial: session.serial, remotePath: session.remotePath, localURL: destinationURL)
        _ = try? await executeAdb(["-s", session.serial, "shell", "rm", "-f", session.remotePath])
    }

    /// Stops recording without saving and removes the temporary file from the phone.
    public func discardScreenRecording(session: ScreenRecordingSession) async {
        if session.process.isRunning {
            kill(session.process.processIdentifier, SIGINT)
            for _ in 0..<30 {
                if !session.process.isRunning { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if session.process.isRunning {
                session.process.terminate()
            }
        }
        _ = try? await executeAdb(["-s", session.serial, "shell", "rm", "-f", session.remotePath])
    }

    // MARK: - APK Helpers

    /// Resolves full device path of an installed package
    public func resolvePackageApkPath(serial: String, packageName: String) async throws -> String {
        let output = try await executeAdb(["-s", serial, "shell", "pm", "path", packageName])
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("package:") {
                return String(trimmed.dropFirst("package:".count))
            }
        }
        throw NSError(domain: "ADBManager", code: 404, userInfo: [NSLocalizedDescriptionKey: "Could not locate APK path for \(packageName)"])
    }

    // MARK: - Screen Mirroring (scrcpy)

    /// Discovers scrcpy binary on macOS. The result is cached so the UI can ask
    /// repeatedly without spawning a `which` process each time.
    public func resolveScrcpyPath() -> String? {
        let cached: (didResolve: Bool, path: String?) = scrcpyLock.withLock {
            (didResolveScrcpy, cachedScrcpyPath)
        }
        if cached.didResolve {
            if let path = cached.path, FileManager.default.isExecutableFile(atPath: path) {
                return path
            }
            return nil
        }

        let possiblePaths = [
            "/opt/homebrew/bin/scrcpy",
            "/usr/local/bin/scrcpy",
            "/opt/local/bin/scrcpy",
            "/usr/bin/scrcpy"
        ]
        for path in possiblePaths where FileManager.default.isExecutableFile(atPath: path) {
            scrcpyLock.withLock {
                cachedScrcpyPath = path
                didResolveScrcpy = true
            }
            return path
        }
        let shellCheck = runProcess(executable: "/usr/bin/which", arguments: ["scrcpy"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (!shellCheck.isEmpty && FileManager.default.isExecutableFile(atPath: shellCheck)) ? shellCheck : nil
        scrcpyLock.withLock {
            cachedScrcpyPath = resolved
            didResolveScrcpy = true
        }
        return resolved
    }

    /// Async wrapper so checking for scrcpy never blocks the main thread.
    public func checkScrcpyAvailability() async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: self.resolveScrcpyPath() != nil)
            }
        }
    }

    public var isScrcpyAvailable: Bool {
        resolveScrcpyPath() != nil
    }

    /// Clears the cached scrcpy lookup so the user can retry after installing it.
    public func resetScrcpyCache() {
        scrcpyLock.withLock {
            cachedScrcpyPath = nil
            didResolveScrcpy = false
        }
    }

    /// Launch Screen Mirroring via scrcpy
    @discardableResult
    public func launchScreenMirror(serial: String, title: String? = nil) async throws -> Process {
        guard let scrcpy = resolveScrcpyPath() else {
            throw NSError(
                domain: "ADBManager",
                code: 404,
                userInfo: [NSLocalizedDescriptionKey: "scrcpy not found. Install it easily with Homebrew: brew install scrcpy"]
            )
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: scrcpy)
        var args = ["-s", serial, "--stay-awake"]
        let windowTitle = title ?? "DroidSync — Screen Mirror"
        args.append(contentsOf: ["--window-title", windowTitle])
        process.arguments = args
        try process.run()
        return process
    }

    // MARK: - Multi-Storage Volume Detection

    /// Detects all storage volumes mounted on the device (Internal storage, MicroSD cards, OTG USB drives)
    public func fetchStorageVolumes(serial: String) async throws -> [StorageVolume] {
        var volumes: [StorageVolume] = []

        // 1. Internal Storage (/sdcard)
        var internalTotal: Int64 = 0
        var internalFree: Int64 = 0
        do {
            let dfOut = try await executeAdb(["-s", serial, "shell", "df", "/sdcard"])
            let dfLines = dfOut.components(separatedBy: .newlines)
            if dfLines.count > 1 {
                let parts = dfLines[1].split(whereSeparator: \.isWhitespace)
                if parts.count >= 4 {
                    internalTotal = (Int64(parts[1]) ?? 0) * 1024
                    internalFree = (Int64(parts[3]) ?? 0) * 1024
                }
            }
        } catch {
            logger.error("Could not read internal storage for \(serial, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw NSError(
                domain: "ADBManager",
                code: 500,
                userInfo: [NSLocalizedDescriptionKey: "Could not read storage information from the phone. Reconnect the device and try again."]
            )
        }
        volumes.append(StorageVolume(
            path: "/sdcard",
            name: "Internal Storage",
            isRemovable: false,
            totalBytes: internalTotal,
            freeBytes: internalFree
        ))

        // 2. Discover external / removable storage (MicroSD cards & USB OTG)
        let checkScript = """
        for d in /storage/*; do
            [ -d "$d" ] || continue
            base="$(basename "$d")"
            if [ "$base" != "emulated" ] && [ "$base" != "self" ] && [ "$base" != "knox" ]; then
                echo "$d"
            fi
        done
        """
        do {
            let extraDirs = try await executeAdb(["-s", serial, "shell", "sh", "-c", checkScript])
            let lines = extraDirs.components(separatedBy: .newlines)
            for line in lines {
                let p = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !p.isEmpty && p.hasPrefix("/storage/") else { continue }
                let volName = (p as NSString).lastPathComponent

                // Query df for this mount
                var volTotal: Int64 = 0
                var volFree: Int64 = 0
                if let dfOut = try? await executeAdb(["-s", serial, "shell", "df", p]) {
                    let dfLines = dfOut.components(separatedBy: .newlines)
                    if dfLines.count > 1 {
                        let parts = dfLines[1].split(whereSeparator: \.isWhitespace)
                        if parts.count >= 4 {
                            volTotal = (Int64(parts[1]) ?? 0) * 1024
                            volFree = (Int64(parts[3]) ?? 0) * 1024
                        }
                    }
                } else {
                    logger.warning("Could not read free space for \(p, privacy: .public)")
                }

                let label = volName.contains("-") ? "SD Card (\(volName))" : "External Storage (\(volName))"
                volumes.append(StorageVolume(
                    path: p,
                    name: label,
                    isRemovable: true,
                    totalBytes: volTotal,
                    freeBytes: volFree
                ))
            }
        } catch {
            // External storage is optional; internal storage is still usable.
            logger.warning("Could not enumerate external storage: \(error.localizedDescription, privacy: .public)")
        }

        return volumes
    }

    // MARK: - On-Device File Operations (Copy / Move)

    /// Copies files or folders directly on Android device storage without transferring over USB
    public func copyOnDevice(serial: String, sourcePaths: [String], destinationDirectory: String) async throws {
        guard !sourcePaths.isEmpty else { return }
        let cleanDest = destinationDirectory.isEmpty ? "/sdcard" : destinationDirectory
        let normalizedDest = cleanDest.hasSuffix("/") ? cleanDest : "\(cleanDest)/"

        for src in sourcePaths {
            let srcParent = (src as NSString).deletingLastPathComponent
            let isSameDir = srcParent == cleanDest || "\(srcParent)/" == normalizedDest

            var targetPath = normalizedDest
            if isSameDir {
                let filename = (src as NSString).lastPathComponent
                let ext = (filename as NSString).pathExtension
                let base = (filename as NSString).deletingPathExtension
                var counter = 1
                repeat {
                    let suffix = counter == 1 ? "_copy" : "_copy \(counter)"
                    let copyName = ext.isEmpty ? "\(base)\(suffix)" : "\(base)\(suffix).\(ext)"
                    targetPath = normalizedDest + copyName
                    counter += 1
                } while await remotePathExists(serial: serial, path: targetPath) && counter <= 100
            }

            let quotedSrc = ShellQuoting.quote(src)
            let quotedTarget = ShellQuoting.quote(targetPath)
            let cmd = "cp -r \(quotedSrc) \(quotedTarget)"
            let res = try await executeAdbDetailed(["-s", serial, "shell", cmd])
            try Self.throwIfFailed(res, action: "Copy \(src)")
        }
    }

    private func remotePathExists(serial: String, path: String) async -> Bool {
        guard let res = try? await executeAdbDetailed(["-s", serial, "shell", "ls", "-d", ShellQuoting.quote(path)]) else {
            return false
        }
        return res.exitCode == 0
    }

    /// Moves files or folders directly on Android device storage
    public func moveOnDevice(serial: String, sourcePaths: [String], destinationDirectory: String) async throws {
        guard !sourcePaths.isEmpty else { return }
        let cleanDest = destinationDirectory.isEmpty ? "/sdcard" : destinationDirectory
        let normalizedDest = cleanDest.hasSuffix("/") ? cleanDest : "\(cleanDest)/"

        for src in sourcePaths {
            let srcParent = (src as NSString).deletingLastPathComponent
            let isSameDir = srcParent == cleanDest || "\(srcParent)/" == normalizedDest
            if isSameDir {
                // Moving to the same directory is a graceful no-op
                continue
            }

            let quotedSrc = ShellQuoting.quote(src)
            let quotedTarget = ShellQuoting.quote(normalizedDest)
            let cmd = "mv \(quotedSrc) \(quotedTarget)"
            let res = try await executeAdbDetailed(["-s", serial, "shell", cmd])
            try Self.throwIfFailed(res, action: "Move \(src)")
        }
    }

    // MARK: - Split APK & Bundle Installer (.xapk, .apks, .apkm)

    /// Install multiple split APKs at once using adb install-multiple
    public func installMultipleApks(serial: String, apkPaths: [String]) async throws -> String {
        guard !apkPaths.isEmpty else {
            throw NSError(domain: "ADBManager", code: 400, userInfo: [NSLocalizedDescriptionKey: "No APKs specified for installation."])
        }
        var args = ["-s", serial, "install-multiple", "-r", "-d", "-t"]
        args.append(contentsOf: apkPaths)
        let res = try await executeAdbDetailed(args)
        let output = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.contains("Failure [") || res.exitCode != 0 {
            let reason = Self.parseInstallFailure(output: output)
            throw NSError(
                domain: "ADBManager",
                code: Int(res.exitCode != 0 ? res.exitCode : 1),
                userInfo: [NSLocalizedDescriptionKey: reason]
            )
        }
        return output.isEmpty ? "Success" : output
    }

    /// Installs an APK or multi-part package archive (.xapk, .apks, .apkm, .zip)
    public func installPackageBundle(serial: String, fileURL: URL) async throws -> String {
        let ext = fileURL.pathExtension.lowercased()
        if ext == "apk" {
            return try await installApk(serial: serial, apkURL: fileURL)
        }

        // Handle archive bundles: .xapk, .apks, .apkm, .zip
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DroidSync_APK_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let unzipRes = runProcessDetailed(executable: "/usr/bin/unzip", arguments: ["-q", "-o", fileURL.path, "-d", tempDir.path])
        if unzipRes.exitCode != 0 {
            throw NSError(domain: "ADBManager", code: Int(unzipRes.exitCode), userInfo: [NSLocalizedDescriptionKey: "Failed to extract package archive \(fileURL.lastPathComponent): \(unzipRes.stderr)"])
        }

        let enumerator = FileManager.default.enumerator(at: tempDir, includingPropertiesForKeys: [.isRegularFileKey])
        var apkPaths: [String] = []
        while let file = enumerator?.nextObject() as? URL {
            if file.pathExtension.lowercased() == "apk" {
                apkPaths.append(file.path)
            }
        }

        if apkPaths.isEmpty {
            throw NSError(domain: "ADBManager", code: 404, userInfo: [NSLocalizedDescriptionKey: "No APK files found inside \(fileURL.lastPathComponent)."])
        }

        if apkPaths.count == 1, let single = apkPaths.first {
            return try await installApk(serial: serial, apkURL: URL(fileURLWithPath: single))
        } else {
            return try await installMultipleApks(serial: serial, apkPaths: apkPaths)
        }
    }
}
