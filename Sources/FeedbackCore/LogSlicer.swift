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
        "InsetsController",
        "hwc-display",
        "BatteryDefender",
        "ECOSession",
        "ECOService",
        "ECOServiceStatsProvider",
        "ExynosC2H264EncComponent",
        "ModeChangeObserver",
        "FeatureFlagsImplExport",
        "ImeLatencyLogger",
        "IwlanNetworkStatusTracker",
        "NullBinder",
        "Surface",
        "pixel-thermal",
        "WifiHAL",
        "bthal.activity",
        "MlConnectedScorer",
        "adbd",
        "FingerprintPerf",
        "DisplayController",
        "MdnsReplySender",
        "ActivityManager",
        "AudioFlinger",
        "InetDiagMessage",
        "TemperatureStateSource",
        "ImpulseStateSource"
    ]

    private static let iosNoisySubsystems: Set<String> = [
        "com.apple.runningboard",
        "com.apple.CoreAnalytics",
        "com.apple.SkyLight",
        "com.apple.FrontBoard",
        "com.apple.BackBoard",
        "com.apple.assertiond",
        "SpringBoard",
        "RunningBoard",
        "MediaSafetyNet",
        "WiFiPolicy",
        "BiomeFoundation",
        "BiomeStorage",
        "locationd",
        "thermalmonitord",
        "bluetoothd",
        "backboardd",
        "DuetActivityScheduler",
        "AppPredictionInternal",
        "RemoteTextInput",
        "IOKit",
        "kernel",
        "QuartzCore",
        "WidgetRenderer_Default"
    ]

    private static let androidLogcatRegex = try! NSRegularExpression(
        pattern: #"^\s*(\d+\.\d+)\s+\d+\s+\d+\s+([VDIWEFA])\s+([^:]+?)\s*:\s*(.*)$"#
    )

    private static let combinedErrorRegex = try! NSRegularExpression(
        pattern: #"(?:\banr\b|\bcrash(?:ed)?\b|\bfatal\b|\buncaught\b|\bsigabrt\b|\bsigsegv\b|\bsegmentation fault\b|\bhttp\s+(?:404|5\d\d)\b|\bstatus\s+(?:404|5\d\d)\b|\bexception\b(?!\s*[\(:=]\s*none\b)|(?<![\w:])error\s*:(?!\s*(?:\(null\)|none\b|0\b)))"#,
        options: [.caseInsensitive]
    )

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
        var rawParsed: [(epoch: Double, level: String, tag: String, message: String, isError: Bool)] = []

        contents.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("---------") else { return }
            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            guard let match = androidLogcatRegex.firstMatch(in: line, range: range), match.numberOfRanges == 5 else {
                return
            }

            let tag = nsLine.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespaces)
            if androidNoisyTags.contains(tag) {
                return
            }

            let epochStr = nsLine.substring(with: match.range(at: 1))
            guard let epoch = Double(epochStr) else { return }
            let message = nsLine.substring(with: match.range(at: 4)).trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { return }

            let level = nsLine.substring(with: match.range(at: 2)).uppercased()
            let isErr = isErrorEntry(level: level, message: message)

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

    /// Parses `YYYY-MM-DD HH:MM:SS.SSSSSS±HHMM` (or `.SSS±HHMM`) using ASCII digits + `timegm`,
    /// avoiding `DateFormatter` overhead for standard `log stream` and `IOSSyslogNormalizer` output.
    static func parseFastIOSTimestamp(_ string: String) -> Double? {
        let bytes = Array(string.utf8)
        let n = bytes.count
        // Minimum: "YYYY-MM-DD HH:MM:SS.S+HHMM" (26 bytes)
        guard n >= 21,
              bytes[4] == 0x2D, bytes[7] == 0x2D,
              (bytes[10] == 0x20 || bytes[10] == 0x54),
              bytes[13] == 0x3A, bytes[16] == 0x3A else {
            return nil
        }

        @inline(__always)
        func digits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= n else { return nil }
            var value = 0
            for i in start..<(start + count) {
                let b = bytes[i]
                guard b >= 0x30 && b <= 0x39 else { return nil }
                value = value * 10 + Int(b - 0x30)
            }
            return value
        }

        guard let year = digits(0, 4),
              let month = digits(5, 2), (1...12).contains(month),
              let day = digits(8, 2), (1...31).contains(day),
              let hour = digits(11, 2), (0...23).contains(hour),
              let minute = digits(14, 2), (0...59).contains(minute),
              let second = digits(17, 2), (0...60).contains(second) else {
            return nil
        }

        var idx = 19
        var fractional = 0.0
        if idx < n && bytes[idx] == 0x2E {
            idx += 1
            var scale = 0.1
            var fracCount = 0
            while idx < n {
                let b = bytes[idx]
                if b >= 0x30 && b <= 0x39 {
                    fractional += Double(b - 0x30) * scale
                    scale *= 0.1
                    fracCount += 1
                    idx += 1
                } else {
                    break
                }
            }
            guard fracCount > 0 else { return nil }
        }

        var offsetSeconds = 0
        if idx < n {
            let tzByte = bytes[idx]
            if tzByte == 0x5A { // 'Z'
                idx += 1
                guard idx == n else { return nil }
            } else if tzByte == 0x2B || tzByte == 0x2D { // '+' or '-'
                let sign = (tzByte == 0x2B) ? 1 : -1
                idx += 1
                guard let tzHours = digits(idx, 2), (0...23).contains(tzHours) else { return nil }
                idx += 2
                if idx < n && bytes[idx] == 0x3A { idx += 1 }
                guard let tzMins = digits(idx, 2), (0...59).contains(tzMins) else { return nil }
                idx += 2
                guard idx == n else { return nil }
                offsetSeconds = sign * (tzHours * 3600 + tzMins * 60)
            } else {
                return nil
            }
        } else {
            return nil
        }

        var tm = Darwin.tm()
        tm.tm_year = Int32(year - 1900)
        tm.tm_mon = Int32(month - 1)
        tm.tm_mday = Int32(day)
        tm.tm_hour = Int32(hour)
        tm.tm_min = Int32(minute)
        tm.tm_sec = Int32(second)
        let utcBase = timegm(&tm)
        // A positive offset like +0800 is ahead of UTC, so subtract it to recover UTC epoch.
        return Double(utcBase - offsetSeconds) + fractional
    }

    @inline(__always)
    private static func lastPathComponentFast(_ path: String) -> String {
        if let slash = path.lastIndex(of: "/") {
            let next = path.index(after: slash)
            if next < path.endIndex {
                return String(path[next...])
            }
        }
        return path
    }

    private static func parseIOSNdjson(
        contents: String,
        recordingStartEpoch: Double?
    ) -> [DeviceLogEntry] {
        let decoder = JSONDecoder()
        var formatterMicros: DateFormatter?
        var formatterMillis: DateFormatter?
        var isoFormatter: ISO8601DateFormatter?

        var rawParsed: [(epoch: Double, level: String, tag: String, message: String, isError: Bool)] = []

        contents.enumerateLines { rawLine, _ in
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return }
            guard let item = try? decoder.decode(IOSLogLine.self, from: data) else { return }

            // Filter noisy OS daemons before timestamp parsing or error regex checks.
            let subsystem = item.subsystem ?? ""
            let processName = item.processImagePath.map(lastPathComponentFast) ?? ""
            if iosNoisySubsystems.contains(subsystem) || iosNoisySubsystems.contains(processName) {
                return
            }

            guard let message = item.eventMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !message.isEmpty,
                  let tsString = item.timestamp else {
                return
            }

            let epoch: Double
            if let fast = parseFastIOSTimestamp(tsString) {
                epoch = fast
            } else {
                let fMicros = formatterMicros ?? {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
                    formatterMicros = f
                    return f
                }()
                let fMillis = formatterMillis ?? {
                    let f = DateFormatter()
                    f.locale = Locale(identifier: "en_US_POSIX")
                    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSZ"
                    formatterMillis = f
                    return f
                }()
                let fISO = isoFormatter ?? {
                    let f = ISO8601DateFormatter()
                    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    isoFormatter = f
                    return f
                }()
                guard let parsedDate = fMicros.date(from: tsString)
                    ?? fMillis.date(from: tsString)
                    ?? fISO.date(from: tsString) else {
                    return
                }
                epoch = parsedDate.timeIntervalSince1970
            }

            let rawLevel = item.messageType ?? "Default"
            let level = normalizedLevel(rawLevel)
            let isErr = isErrorEntry(level: rawLevel, message: message)

            let tag: String
            if !subsystem.isEmpty {
                tag = subsystem
            } else if !processName.isEmpty {
                tag = processName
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
        let nsMessage = message as NSString
        let range = NSRange(location: 0, length: nsMessage.length)
        return combinedErrorRegex.firstMatch(in: message, range: range) != nil
    }
}
