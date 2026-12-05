import CoreGraphics
import FeedbackCore
import Foundation

enum CaptureSource: Equatable, Hashable, Sendable {
    case desktop(displayID: CGDirectDisplayID?)
    case android(serial: String, name: String)
    case iosSimulator(udid: String, name: String)

    var isMobile: Bool {
        switch self {
        case .desktop:
            return false
        case .android, .iosSimulator:
            return true
        }
    }

    var sourceLabel: String {
        switch self {
        case .desktop:
            return "Desktop"
        case .android(_, let name):
            return "Android · \(name)"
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
        case .iosSimulator(_, let name):
            return name
        }
    }
}

struct MobileDevice: Sendable, Equatable, Hashable {
    enum Kind: Sendable, Equatable, Hashable {
        case android
        case iosSimulator
    }

    let id: String
    let name: String
    let kind: Kind

    var captureSource: CaptureSource {
        switch kind {
        case .android:
            return .android(serial: id, name: name)
        case .iosSimulator:
            return .iosSimulator(udid: id, name: name)
        }
    }

    var menuTitle: String {
        switch kind {
        case .android:
            return "Android · \(name)"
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
        findExecutable(
            named: "adb",
            extraPaths: ["~/Library/Android/sdk/platform-tools/adb"]
        )
    }

    static func findScrcpy() -> String? {
        findExecutable(named: "scrcpy")
    }

    static func discoverMobileDevices() async -> [MobileDevice] {
        async let android = discoverAndroidDevices()
        async let ios = discoverBootedSimulators()
        return await (android + ios)
    }

    private static func discoverAndroidDevices() async -> [MobileDevice] {
        guard let adbPath = findADB() else { return [] }
        guard let output = await runQuickCommand(executable: adbPath, arguments: ["devices", "-l"]) else {
            return []
        }

        var devices: [MobileDevice] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("List of devices") else { continue }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2, parts[1] == "device" else { continue }

            let serial = String(parts[0])
            var name = serial
            for token in parts.dropFirst(2) {
                if token.hasPrefix("model:") {
                    name = String(token.dropFirst("model:".count)).replacingOccurrences(of: "_", with: " ")
                    break
                }
            }
            devices.append(MobileDevice(id: serial, name: name, kind: .android))
        }
        return devices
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
