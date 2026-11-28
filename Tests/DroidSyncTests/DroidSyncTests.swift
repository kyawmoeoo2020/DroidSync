import XCTest
@testable import DroidSync

final class ShellQuotingTests: XCTestCase {
    func testQuotesPlainPath() {
        XCTAssertEqual(ShellQuoting.quote("/sdcard/DCIM"), "'/sdcard/DCIM'")
    }

    func testEscapesEmbeddedSingleQuote() {
        XCTAssertEqual(ShellQuoting.quote("/sdcard/It's here"), "'/sdcard/It'\\''s here'")
    }

    func testHandlesEmptyString() {
        XCTAssertEqual(ShellQuoting.quote(""), "''")
    }
}

final class DeviceListParsingTests: XCTestCase {
    func testParsesConnectedUnauthorizedAndOfflineDevices() {
        let output = """
        List of devices attached
        R58M12345\tdevice product:beyond1 model:SM_G973F device:beyond1 transport_id:1
        ABCDEF\tunauthorized usb:1-1 transport_id:2
        192.168.1.50:5555\toffline transport_id:3
        """

        let devices = ADBManager.parseDeviceList(output)

        XCTAssertEqual(devices.count, 3)
        XCTAssertEqual(devices[0].connectionState, .connected)
        XCTAssertEqual(devices[0].model, "SM G973F")
        XCTAssertEqual(devices[1].connectionState, .unauthorized)
        XCTAssertEqual(devices[2].connectionState, .offline)
    }

    func testConnectionStateGuidance() {
        XCTAssertNil(DeviceConnectionState.connected.guidance)
        XCTAssertNotNil(DeviceConnectionState.unauthorized.guidance)
        XCTAssertNotNil(DeviceConnectionState.offline.guidance)
        XCTAssertTrue(DeviceConnectionState.connected.isUsable)
        XCTAssertFalse(DeviceConnectionState.unauthorized.isUsable)
    }

    func testIgnoresHeaderAndEmptyLines() {
        let output = "List of devices attached\n\n"
        XCTAssertTrue(ADBManager.parseDeviceList(output).isEmpty)
    }
}

final class InstallFailureParsingTests: XCTestCase {
    func testSignatureMismatch() {
        let message = ADBManager.parseInstallFailure(output: "Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE]")
        XCTAssertTrue(message.contains("Signature mismatch"))
    }

    func testVersionDowngrade() {
        let message = ADBManager.parseInstallFailure(output: "Failure [INSTALL_FAILED_VERSION_DOWNGRADE]")
        XCTAssertTrue(message.contains("downgrade"))
    }

    func testUnknownFailureKeepsOutput() {
        let message = ADBManager.parseInstallFailure(output: "Failure [SOMETHING_NEW: details]")
        XCTAssertTrue(message.contains("SOMETHING_NEW"))
    }
}

final class CommandFailureDetectionTests: XCTestCase {
    private func result(_ output: String, code: Int32) -> ADBManager.ProcessExecutionResult {
        ADBManager.ProcessExecutionResult(stdout: output, stderr: "", exitCode: code)
    }

    func testNonZeroExitCodeThrows() {
        XCTAssertThrowsError(
            try ADBManager.throwIfFailed(result("", code: 1), action: "Delete")
        )
    }

    func testPermissionDeniedWithZeroExitCodeThrows() {
        XCTAssertThrowsError(
            try ADBManager.throwIfFailed(
                result("rm: /sdcard/x: Permission denied", code: 0),
                action: "Delete"
            )
        )
    }

    func testSuccessDoesNotThrow() {
        XCTAssertNoThrow(
            try ADBManager.throwIfFailed(result("", code: 0), action: "Create folder")
        )
    }
}

final class NetworkParsingTests: XCTestCase {
    func testParsesIPFromAndroidIPOutput() {
        let line = "    inet 192.168.1.155/24 brd 192.168.1.255 scope global wlan0"
        XCTAssertEqual(ADBManager.parseIPAddress(line), "192.168.1.155")
    }

    func testEmptyIPOutput() {
        XCTAssertEqual(ADBManager.parseIPAddress(""), "")
        XCTAssertEqual(ADBManager.parseIPAddress("no address here"), "")
    }
}

final class TransferTaskTests: XCTestCase {
    func testProgressFraction() {
        let task = TransferTask(
            filename: "video.mp4",
            sourcePath: "/sdcard/video.mp4",
            destinationPath: "/tmp/video.mp4",
            direction: .download,
            totalBytes: 1000,
            transferredBytes: 250
        )
        XCTAssertEqual(task.progressFraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(task.percentageText, "25%")
    }

    func testCompletedTaskIsAlwaysFull() {
        let task = TransferTask(
            filename: "video.mp4",
            sourcePath: "a",
            destinationPath: "b",
            direction: .download,
            status: .completed,
            totalBytes: 0
        )
        XCTAssertEqual(task.progressFraction, 1.0)
    }

    func testZeroTotalDoesNotCrash() {
        let task = TransferTask(
            filename: "file",
            sourcePath: "a",
            destinationPath: "b",
            direction: .upload
        )
        XCTAssertEqual(task.progressFraction, 0.0)
        XCTAssertEqual(task.formattedProgress, "0 bytes")
    }
}

final class StorageMathTests: XCTestCase {
    func testVolumeUsedBytes() {
        let volume = StorageVolume(
            path: "/sdcard",
            name: "Internal",
            isRemovable: false,
            totalBytes: 1000,
            freeBytes: 400
        )
        XCTAssertEqual(volume.usedBytes, 600)
    }

    func testStorageInfoPercentage() {
        let info = StorageInfo(totalBytes: 2000, freeBytes: 500)
        XCTAssertEqual(info.usedBytes, 1500)
        XCTAssertEqual(info.usedPercentage, 0.75, accuracy: 0.0001)
    }

    func testZeroTotalPercentageIsZero() {
        XCTAssertEqual(StorageInfo().usedPercentage, 0.0)
    }
}

final class DirectorySizeTests: XCTestCase {
    func testSumsRegularFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DroidSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data(repeating: 0, count: 100).write(to: root.appendingPathComponent("a.bin"))
        try Data(repeating: 0, count: 250).write(to: root.appendingPathComponent("b.bin"))

        XCTAssertEqual(ADBManager.directorySize(at: root), 350)
        let result = ADBManager.localFileSizes(at: root)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.sizes["a.bin"], 100)
    }

    func testMissingDirectoryIsZero() {
        let missing = URL(fileURLWithPath: "/tmp/does-not-exist-\(UUID().uuidString)")
        XCTAssertEqual(ADBManager.directorySize(at: missing), 0)
    }
}
