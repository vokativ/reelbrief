import AVFoundation
import CoreGraphics
import FeedbackCore
import Foundation

enum CaptureSource: Equatable, Hashable, Sendable {
    case desktop(displayID: CGDirectDisplayID?)
    case android(serial: String, name: String)
    case iosDevice(cmioUniqueID: String, udid: String?, name: String)
    case iosSimulator(udid: String, name: String)

    var isMobile: Bool {
        switch self {
        case .desktop:
            return false
        case .android, .iosDevice, .iosSimulator:
            return true
        }
    }

    var sourceLabel: String {
        switch self {
        case .desktop:
            return "Desktop"
        case .android(_, let name):
            return "Android · \(name)"
        case .iosDevice(_, _, let name):
            return "iPhone · \(name)"
        case .iosSimulator(_, let name):
            return "iOS Simulator · \(name)"
        }
    }

    var shortLabel: String {
        switch self {
        case .desktop:
            return "Desktop"
        case .android(_, let name):
            return name
        case .iosDevice(_, _, let name):
            return name
        case .iosSimulator(_, let name):
            return name
        }
    }
}

struct MobileDevice: Sendable, Equatable, Hashable {
    enum Kind: Sendable, Equatable, Hashable {
        case android
        case iosDevice
        case iosSimulator
    }

    let id: String
    let name: String
    let kind: Kind
    let udid: String?
    let isWireless: Bool

    init(
        id: String,
        name: String,
        kind: Kind,
        udid: String? = nil,
        isWireless: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.udid = udid
        self.isWireless = isWireless
    }

    var captureSource: CaptureSource {
        switch kind {
        case .android:
            return .android(serial: id, name: name)
        case .iosDevice:
            return .iosDevice(cmioUniqueID: id, udid: udid, name: name)
        case .iosSimulator:
            return .iosSimulator(udid: id, name: name)
        }
    }

    var menuTitle: String {
        switch kind {
        case .android:
            return "Android · \(name)" + (isWireless ? " (Wi-Fi)" : " (USB)")
        case .iosDevice:
            return "iPhone · \(name) (USB)"
        case .iosSimulator:
            return "iOS Simulator · \(name)"
        }
    }
}

enum DeviceDiscovery {
    static func findExecutable(named name: String, extraPaths: [String] = []) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ] + extraPaths.map { $0.replacingOccurrences(of: "~", with: home) }

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func findADB() -> String? {
        DependencyChecker.findAndroidExecutable("adb")
    }

    static func findScrcpy() -> String? {
        DependencyChecker.findAndroidExecutable("scrcpy")
    }

    static func findIdeviceID() -> String? {
        findExecutable(named: "idevice_id")
    }

    static func findIdeviceSyslog() -> String? {
        findExecutable(named: "idevicesyslog")
    }

    static func discoverMobileDevices() async -> [MobileDevice] {
        async let android = discoverAndroidDevices()
        async let iosDevices = discoverPhysicalIOSDevices()
        async let simulators = discoverBootedSimulators()
        return await (android + iosDevices + simulators)
    }

    private static func discoverAndroidDevices() async -> [MobileDevice] {
        guard let adbPath = findADB() else { return [] }
        guard let output = await runQuickCommand(executable: adbPath, arguments: ["devices", "-l"]) else {
            return []
        }

        return ADBDeviceParser.parseDevicesOutput(output).map { parsed in
            MobileDevice(
                id: parsed.serial,
                name: parsed.name,
                kind: .android,
                isWireless: parsed.isWireless
            )
        }
    }

    private static func discoverPhysicalIOSDevices() async -> [MobileDevice] {
        IOSUSBCapture.enableScreenCaptureDevices()
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        let iosDevices = session.devices
            .filter { $0.modelID == "iOS Device" && $0.isConnected }
            .sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
        guard !iosDevices.isEmpty else { return [] }

        // Only attach a hardware UDID for optional app logs when there is an unambiguous 1-to-1 match.
        var matchedUDID: String?
        if iosDevices.count == 1, let ideviceIDPath = findIdeviceID(),
           let output = await runQuickCommand(executable: ideviceIDPath, arguments: ["-l"]) {
            let udids = output
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if udids.count == 1 {
                matchedUDID = udids[0]
            }
        }

        return iosDevices.map { device in
            MobileDevice(
                id: device.uniqueID,
                name: device.localizedName,
                kind: .iosDevice,
                udid: iosDevices.count == 1 ? matchedUDID : nil,
                isWireless: false
            )
        }
    }

    private static func discoverBootedSimulators() async -> [MobileDevice] {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xcrun") else { return [] }
        guard let output = await runQuickCommand(
            executable: "/usr/bin/xcrun",
            arguments: ["simctl", "list", "devices", "booted", "--json"]
        ),
        let data = output.data(using: .utf8),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let devicesMap = json["devices"] as? [String: [[String: Any]]] else {
            return []
        }

        var result: [MobileDevice] = []
        for (_, list) in devicesMap {
            for item in list {
                guard let state = item["state"] as? String, state == "Booted",
                      let udid = item["udid"] as? String,
                      let name = item["name"] as? String else {
                    continue
                }
                result.append(MobileDevice(id: udid, name: name, kind: .iosSimulator))
            }
        }
        return result.sorted { $0.name < $1.name }
    }

    private static func runQuickCommand(executable: String, arguments: [String]) async -> String? {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return nil }
                return String(data: data, encoding: .utf8)
            } catch {
                return nil
            }
        }.value
    }
}
