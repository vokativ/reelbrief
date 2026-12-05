import Foundation

public enum DeviceLogPlatform: String, Codable, Sendable {
    case androidLogcat
    case iosNdjson
}

public struct DeviceLogEntry: Codable, Sendable, Equatable {
    public let timestampEpoch: Double
    public let relativeSec: Double
    public let level: String
    public let tag: String
    public let message: String
    public let isError: Bool

    public init(
        timestampEpoch: Double,
        relativeSec: Double,
        level: String,
        tag: String,
        message: String,
        isError: Bool
    ) {
        self.timestampEpoch = timestampEpoch
        self.relativeSec = relativeSec
        self.level = level
        self.tag = tag
        self.message = message
        self.isError = isError
    }
}

public enum LogSlicer {
    private static let androidNoisyTags: Set<String> = [
        "chatty",
        "BufferQueueProducer",
        "SurfaceFlinger",
        "gralloc4",
        "hwcomposer",
        "Choreographer",
        "ViewRootImpl",
        "OpenGLRenderer",
        "InputTransport",
        "InsetsController"
    ]

    private static let iosNoisySubsystems: Set<String> = [
        "com.apple.runningboard",
        "com.apple.CoreAnalytics",
        "com.apple.SkyLight",
        "com.apple.FrontBoard",
        "com.apple.BackBoard",
        "com.apple.assertiond"
    ]

    private static let errorKeywords: [String] = [
        "exception",
        "fatal",
        "crash",
        "anr",
        "uncaught",
        "http 500",
        "http 404",
        "status 500",
        "status 404",
        " 500 ",
        " 404 ",
        "error:",
        "segmentation fault",
        "sigabrt",
        "sigsegv"
    ]

    public static func parse(
        url: URL,
        platform: DeviceLogPlatform,
        recordingStartEpoch: Double?
    ) throws -> [DeviceLogEntry] {
        let contents = try String(contentsOf: url, encoding: .utf8)
        return parse(contents: contents, platform: platform, recordingStartEpoch: recordingStartEpoch)
    }

    public static func parse(
        contents: String,
        platform: DeviceLogPlatform,
        recordingStartEpoch: Double?
    ) -> [DeviceLogEntry] {
        switch platform {
        case .androidLogcat:
            return parseAndroidLogcat(contents: contents, recordingStartEpoch: recordingStartEpoch)
        case .iosNdjson:
            return parseIOSNdjson(contents: contents, recordingStartEpoch: recordingStartEpoch)
        }
    }

    /// Slices entries inside `[targetSec - windowBeforeSec, targetSec + windowAfterSec]`,
    /// prioritizing errors and entries closest to `targetSec`, capped at `maxEntries`, returned chronologically.
    public static func slice(
        entries: [DeviceLogEntry],
        around targetSec: Double,
        windowBeforeSec: Double = 8.0,
        windowAfterSec: Double = 2.0,
        maxEntries: Int = 25
    ) -> [DeviceLogEntry] {
        let minSec = targetSec - windowBeforeSec
        let maxSec = targetSec + windowAfterSec
        let inWindow = entries.filter { $0.relativeSec >= minSec && $0.relativeSec <= maxSec }
        guard inWindow.count > maxEntries else {
            return inWindow.sorted { $0.relativeSec < $1.relativeSec }
        }

        let errors = inWindow
            .filter(\.isError)
            .sorted { abs($0.relativeSec - targetSec) < abs($1.relativeSec - targetSec) }
        let nonErrors = inWindow
            .filter { !$0.isError }
            .sorted { abs($0.relativeSec - targetSec) < abs($1.relativeSec - targetSec) }

        var selected: [DeviceLogEntry] = Array(errors.prefix(maxEntries))
        let remaining = maxEntries - selected.count
        if remaining > 0 {
            selected.append(contentsOf: nonErrors.prefix(remaining))
        }
        return selected.sorted { $0.relativeSec < $1.relativeSec }
    }

    // MARK: - Android Logcat (`adb logcat -v epoch,usec`)

    private static func parseAndroidLogcat(
        contents: String,
        recordingStartEpoch: Double?
    ) -> [DeviceLogEntry] {
        // Example: 1733400010.123456  1234  5678 E OkHttp  : HTTP 500 Internal Server Error
        let pattern = #"^\s*(\d+\.\d+)\s+\d+\s+\d+\s+([VDIWEFA])\s+([^:]+?)\s*:\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var rawParsed: [(epoch: Double, level: String, tag: String, message: String, isError: Bool)] = []

        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("---------") else { continue }
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges == 5 else {
                continue
            }

            let epochStr = nsLine.substring(with: match.range(at: 1))
            guard let epoch = Double(epochStr) else { continue }
            let level = nsLine.substring(with: match.range(at: 2)).uppercased()
            let tag = nsLine.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
            let message = nsLine.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { continue }

            let isErr = isErrorEntry(level: level, message: message)
            if !isErr && androidNoisyTags.contains(tag) {
                continue
            }

            rawParsed.append((epoch, normalizedLevel(level), tag, message, isErr))
        }

        guard let anchor = recordingStartEpoch ?? rawParsed.first?.epoch else { return [] }
        return rawParsed.map { item in
            DeviceLogEntry(
                timestampEpoch: item.epoch,
                relativeSec: item.epoch - anchor,
                level: item.level,
                tag: item.tag,
                message: item.message,
                isError: item.isError
            )
        }
    }

    // MARK: - iOS Simulator / Device NDJSON (`log stream --style ndjson`)

    private struct IOSLogLine: Decodable {
        let timestamp: String?
        let messageType: String?
        let subsystem: String?
        let category: String?
        let processImagePath: String?
        let eventMessage: String?
    }

    private static func parseIOSNdjson(
        contents: String,
        recordingStartEpoch: Double?
    ) -> [DeviceLogEntry] {
        let decoder = JSONDecoder()
        let formatterMicros = DateFormatter()
        formatterMicros.locale = Locale(identifier: "en_US_POSIX")
        formatterMicros.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"

        let formatterMillis = DateFormatter()
        formatterMillis.locale = Locale(identifier: "en_US_POSIX")
        formatterMillis.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSZ"

        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var rawParsed: [(epoch: Double, level: String, tag: String, message: String, isError: Bool)] = []

        for rawLine in contents.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { continue }
            guard let item = try? decoder.decode(IOSLogLine.self, from: data) else { continue }
            guard let message = item.eventMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !message.isEmpty,
                  let tsString = item.timestamp else {
                continue
            }

            let date = formatterMicros.date(from: tsString)
                ?? formatterMillis.date(from: tsString)
                ?? isoFormatter.date(from: tsString)
            guard let parsedDate = date else { continue }
            let epoch = parsedDate.timeIntervalSince1970

            let rawLevel = item.messageType ?? "Default"
            let level = normalizedLevel(rawLevel)
            let isErr = isErrorEntry(level: rawLevel, message: message)

            let subsystem = item.subsystem ?? ""
            if !isErr && iosNoisySubsystems.contains(subsystem) {
                continue
            }

            let tag: String
            if !subsystem.isEmpty {
                tag = subsystem
            } else if let path = item.processImagePath, !path.isEmpty {
                tag = URL(fileURLWithPath: path).lastPathComponent
            } else if let cat = item.category, !cat.isEmpty {
                tag = cat
            } else {
                tag = "iOS"
            }

            rawParsed.append((epoch, level, tag, message, isErr))
        }

        guard let anchor = recordingStartEpoch ?? rawParsed.first?.epoch else { return [] }
        return rawParsed.map { item in
            DeviceLogEntry(
                timestampEpoch: item.epoch,
                relativeSec: item.epoch - anchor,
                level: item.level,
                tag: item.tag,
                message: item.message,
                isError: item.isError
            )
        }
    }

    private static func normalizedLevel(_ raw: String) -> String {
        switch raw.uppercased() {
        case "E", "ERROR": return "ERROR"
        case "F", "A", "FATAL", "FAULT": return "FATAL"
        case "W", "WARN", "WARNING": return "WARN"
        case "I", "INFO": return "INFO"
        case "D", "DEBUG": return "DEBUG"
        case "V", "VERBOSE": return "VERBOSE"
        default: return raw.uppercased()
        }
    }

    private static func isErrorEntry(level: String, message: String) -> Bool {
        let up = level.uppercased()
        if up == "E" || up == "F" || up == "A" || up == "ERROR" || up == "FATAL" || up == "FAULT" {
            return true
        }
        let lower = " " + message.lowercased() + " "
        return errorKeywords.contains { lower.contains($0) }
    }
}
