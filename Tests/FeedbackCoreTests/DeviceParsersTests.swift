import FeedbackCore
import Foundation
import XCTest

final class DeviceParsersTests: XCTestCase {
    func testADBDeviceParserHandlesUSBWirelessAndSpacesInSerial() {
        let output = """
        * daemon started successfully
        List of devices attached
        R5CT1234567            device usb:1-1 product:dm3q model:SM_S918B device:dm3q transport_id:1
        192.0.2.42:5555        device product:panther model:Pixel_7 device:panther transport_id:2
        adb-EXAMPLE123456 (2)._adb-tls-connect._tcp   device product:panther model:Pixel_7 transport_id:3
        emulator-5554          offline transport_id:4
        ABC999                 unauthorized transport_id:5
        no-model-serial        device transport_id:6
        """

        let devices = ADBDeviceParser.parseDevicesOutput(output)
        XCTAssertEqual(devices.count, 4)

        XCTAssertEqual(devices[0], ParsedADBDevice(serial: "R5CT1234567", name: "SM S918B", isWireless: false))
        XCTAssertEqual(devices[1], ParsedADBDevice(serial: "192.0.2.42:5555", name: "Pixel 7", isWireless: true))
        XCTAssertEqual(
            devices[2],
            ParsedADBDevice(serial: "adb-EXAMPLE123456 (2)._adb-tls-connect._tcp", name: "Pixel 7", isWireless: true)
        )
        XCTAssertEqual(devices[3], ParsedADBDevice(serial: "no-model-serial", name: "no-model-serial", isWireless: false))
    }

    func testIOSSyslogNormalizerProducesValidLogSlicerNDJSON() {
        let tz = TimeZone(secondsFromGMT: 8 * 3600)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let refDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 46, second: 20))!

        let sample = """
        [connected:00000000-0000000000000000]
        Dec 30 00:46:18.311954 MyAppHelper()[0] <Notice>: album sync started
        Dec 30 00:46:19.125 MyApp(com.example.myapp)[412] <Error>: Failed "save" at C:\\path\\file
        Dec 30 00:46:21.500000 MyAppService()[73] <Fault>: Watchdog timeout
        [disconnected:00000000-0000000000000000]
        """

        let ndjson = IOSSyslogNormalizer.normalize(contents: sample, referenceDate: refDate, timeZone: tz)
        let lines = ndjson.components(separatedBy: .newlines).filter { !$0.isEmpty }
        XCTAssertEqual(lines.count, 3)

        let anchorDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 46, second: 18))!
        let entries = LogSlicer.parse(
            contents: ndjson,
            platform: .iosNdjson,
            recordingStartEpoch: anchorDate.timeIntervalSince1970
        )
        XCTAssertEqual(entries.count, 3)

        XCTAssertEqual(entries[0].level, "DEFAULT")
        XCTAssertEqual(entries[0].tag, "MyAppHelper")
        XCTAssertEqual(entries[0].message, "album sync started")
        XCTAssertEqual(entries[0].relativeSec, 0.311954, accuracy: 0.001)
        XCTAssertFalse(entries[0].isError)

        XCTAssertEqual(entries[1].level, "ERROR")
        XCTAssertEqual(entries[1].tag, "com.example.myapp")
        XCTAssertEqual(entries[1].message, "Failed \"save\" at C:\\path\\file")
        XCTAssertEqual(entries[1].relativeSec, 1.125, accuracy: 0.001)
        XCTAssertTrue(entries[1].isError)

        XCTAssertEqual(entries[2].level, "FATAL")
        XCTAssertEqual(entries[2].tag, "MyAppService")
        XCTAssertEqual(entries[2].relativeSec, 3.5, accuracy: 0.001)
        XCTAssertTrue(entries[2].isError)

        let sliced = LogSlicer.slice(entries: entries, around: 2.0, windowBeforeSec: 1.5, windowAfterSec: 2.0)
        XCTAssertEqual(sliced.count, 2)
        XCTAssertEqual(sliced[0].tag, "com.example.myapp")
        XCTAssertEqual(sliced[1].tag, "MyAppService")
    }

    func testIOSSyslogNormalizerHandlesYearRollover() {
        let utc = TimeZone(secondsFromGMT: 0)!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc

        // Reference is Jan 1, 2027 00:00:05 UTC; log line from 10 seconds earlier should be Dec 31, 2026.
        let janRef = cal.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 0, minute: 0, second: 5))!
        let decLine = "Dec 31 23:59:55.100000 MyApp(com.example.app)[10] <Info>: rollover test"
        let normalizedDec = IOSSyslogNormalizer.normalizeLine(decLine, referenceDate: janRef, timeZone: utc)
        XCTAssertNotNil(normalizedDec)
        XCTAssertTrue(normalizedDec?.contains("2026-12-31 23:59:55.100000+0000") == true)

        // Reference is Dec 31, 2026 23:59:55 UTC; log line from 10 seconds later should be Jan 1, 2027.
        let decRef = cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 55))!
        let janLine = "Jan  1 00:00:05.200000 MyApp(com.example.app)[10] <Info>: forward rollover"
        let normalizedJan = IOSSyslogNormalizer.normalizeLine(janLine, referenceDate: decRef, timeZone: utc)
        XCTAssertNotNil(normalizedJan)
        XCTAssertTrue(normalizedJan?.contains("2027-01-01 00:00:05.200000+0000") == true)
    }

    func testDependencyCheckerDetectsOptionalIdeviceTools() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-deps-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        for tool in ["idevicesyslog", "idevice_id"] {
            let path = tmp.appendingPathComponent(tool).path
            FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }

        let status = DependencyChecker.check(searchDirectories: [tmp.path], xcrunPath: "/nonexistent/xcrun", appleSpeechAvailable: true)
        XCTAssertTrue(status.isFeedbackReady)
        XCTAssertTrue(status.hasIdeviceSyslog)
        XCTAssertTrue(status.hasIdeviceID)
    }

    func testAndroidToolsDownloaderVerifiesSHA256() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-sha-\(UUID().uuidString).bin")
        try Data("reelbrief".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // echo -n "reelbrief" | shasum -a 256
        let expected = try AndroidToolsDownloader.verifySHA256(
            of: tmp,
            expected: "61a6b2bed151d6127f197e6d10a74e3867ad259e31b99b45786c24b8f15e3288"
        )
        XCTAssertEqual(expected.count, 64)
        XCTAssertThrowsError(try AndroidToolsDownloader.verifySHA256(of: tmp, expected: String(repeating: "0", count: 64)))
    }

    func testDependencyCheckerAndroidSearchOrderAndIgnoreFlag() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("reelbrief-android-order-\(UUID().uuidString)")
        let sdkDir = root.appendingPathComponent("sdk")
        let sdkPlatformTools = sdkDir.appendingPathComponent("platform-tools")
        let bundledDir = root.appendingPathComponent("bundled")
        try FileManager.default.createDirectory(at: sdkPlatformTools, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bundledDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sdkADB = sdkPlatformTools.appendingPathComponent("adb").path
        let bundledADB = bundledDir.appendingPathComponent("adb").path
        FileManager.default.createFile(atPath: sdkADB, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: bundledADB, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let normal = DependencyChecker.findAndroidExecutable(
            "adb",
            environment: ["ANDROID_HOME": sdkDir.path, "PATH": "/usr/bin"],
            bundledAndroidDir: bundledDir
        )
        XCTAssertEqual(normal, sdkADB)

        let ignored = DependencyChecker.findAndroidExecutable(
            "adb",
            environment: ["ANDROID_HOME": sdkDir.path, "PATH": "/usr/bin", "REELBRIEF_IGNORE_SYSTEM_ANDROID_TOOLS": "1"],
            bundledAndroidDir: bundledDir
        )
        XCTAssertEqual(ignored, bundledADB)
    }

    func testLogSlicerFiltersOSNoiseAndFalsePositivesWhileKeepingAppErrors() {
        let iosLogs = """
        {"timestamp":"2026-12-30 01:30:07.000000+0800","messageType":"Error","subsystem":"","processImagePath":"/SpringBoard","eventMessage":"attention client lost event tag is not a number: (null)"}
        {"timestamp":"2026-12-30 01:30:07.100000+0800","messageType":"Debug","subsystem":"","processImagePath":"/MediaSafetyNet","eventMessage":"MediaSafetyNet state: CameraException(None)"}
        {"timestamp":"2026-12-30 01:30:07.200000+0800","messageType":"Info","subsystem":"","processImagePath":"/locationd","eventMessage":"scanRange,0.000000,distanceTraveled,0.000000"}
        {"timestamp":"2026-12-30 01:30:07.300000+0800","messageType":"Info","subsystem":"","processImagePath":"/RunningBoard","eventMessage":"PERF: acquireAssertionWithDescriptor:error:"}
        {"timestamp":"2026-12-30 01:30:07.400000+0800","messageType":"Info","subsystem":"app.haypic","processImagePath":"/HayPic","eventMessage":"Album loaded"}
        {"timestamp":"2026-12-30 01:30:07.500000+0800","messageType":"Error","subsystem":"app.haypic","processImagePath":"/HayPic","eventMessage":"Album load failed: HTTP 500"}
        """
        let iosEntries = LogSlicer.parse(contents: iosLogs, platform: .iosNdjson, recordingStartEpoch: nil)
        XCTAssertEqual(iosEntries.count, 2)
        XCTAssertEqual(iosEntries[0].tag, "app.haypic")
        XCTAssertFalse(iosEntries[0].isError)
        XCTAssertEqual(iosEntries[1].tag, "app.haypic")
        XCTAssertTrue(iosEntries[1].isError)

        let androidLogs = """
        1798566057.100000  1000  1000 E hwc-display: [PrimaryDisplay] resetColorMappingInfoForClientComp error(-22)
        1798566057.200000  1000  1000 E BatteryDefender: Failed to read /sys/devices/platform/google,charger/adv_state
        1798566057.300000  1000  1000 I HayPicDebug: Opening example album
        1798566057.400000  1000  1000 E HayPicDebug: Album load failed: HTTP 500
        """
        let androidEntries = LogSlicer.parse(contents: androidLogs, platform: .androidLogcat, recordingStartEpoch: nil)
        XCTAssertEqual(androidEntries.count, 2)
        XCTAssertEqual(androidEntries[0].tag, "HayPicDebug")
        XCTAssertFalse(androidEntries[0].isError)
        XCTAssertEqual(androidEntries[1].tag, "HayPicDebug")
        XCTAssertTrue(androidEntries[1].isError)
    }
}
