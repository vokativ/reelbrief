import Foundation

public struct ParsedADBDevice: Sendable, Equatable, Hashable {
    public let serial: String
    public let name: String
    public let isWireless: Bool

    public init(serial: String, name: String, isWireless: Bool) {
        self.serial = serial
        self.name = name
        self.isWireless = isWireless
    }
}

public enum ADBDeviceParser {
    private static let lineRegex = try! NSRegularExpression(
        pattern: #"^(.+?)\s+(device|offline|unauthorized|recovery|sideload|bootloader|no permissions)(?:\s+(.*))?$"#
    )
    private static let hostPortRegex = try! NSRegularExpression(pattern: #"^.+:\d+$"#)

    /// Parses `adb devices -l` output, keeping only authorized `device` entries.
    /// Supports wireless mDNS serials that contain spaces (e.g. `adb-XYZ (2)._adb-tls-connect._tcp`).
    public static func parseDevicesOutput(_ output: String) -> [ParsedADBDevice] {
        var devices: [ParsedADBDevice] = []
        output.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix("List of devices"),
                  !line.hasPrefix("*") else {
                return
            }

            let nsLine = line as NSString
            let range = NSRange(location: 0, length: nsLine.length)
            guard let match = lineRegex.firstMatch(in: line, range: range), match.numberOfRanges >= 3 else {
                return
            }

            let state = nsLine.substring(with: match.range(at: 2))
            guard state == "device" else { return }

            let serial = nsLine.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !serial.isEmpty else { return }

            var name = serial
            if match.numberOfRanges >= 4 && match.range(at: 3).location != NSNotFound {
                let metadata = nsLine.substring(with: match.range(at: 3))
                for token in metadata.split(whereSeparator: { $0.isWhitespace }) {
                    if token.hasPrefix("model:") {
                        let modelValue = String(token.dropFirst("model:".count))
                            .replacingOccurrences(of: "_", with: " ")
                        if !modelValue.isEmpty {
                            name = modelValue
                        }
                        break
                    }
                }
            }

            let serialRange = NSRange(location: 0, length: (serial as NSString).length)
            let isHostPort = hostPortRegex.firstMatch(in: serial, range: serialRange) != nil
            let isMDNS = serial.contains("._adb-tls-connect._tcp") || serial.contains("._adb._tcp")
            let isWireless = isHostPort || isMDNS

            devices.append(ParsedADBDevice(serial: serial, name: name, isWireless: isWireless))
        }
        return devices
    }
}

public enum IOSSyslogNormalizer {
    private static let months: [String: Int] = [
        "Jan": 1, "Feb": 2, "Mar": 3, "Apr": 4,
        "May": 5, "Jun": 6, "Jul": 7, "Aug": 8,
        "Sep": 9, "Oct": 10, "Nov": 11, "Dec": 12
    ]

    // Example: Dec 30 00:46:18.313745 backboardd(BackBoardHIDEventProcessors)[73] <Debug>: Motion event ...
    private static let lineRegex = try! NSRegularExpression(
        pattern: #"^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?\s+([^\s(\[]+)(?:\(([^)]*)\))?\[(\d+)\]\s+<([^>]+)>:\s*(.*)$"#
    )

    private struct ReferenceContext {
        let referenceDate: Date
        let timeZone: TimeZone
        let refYear: Int
        let refMonth: Int
        let refOffsetSeconds: Int
        let refOffsetString: String
        let hasDSTTransitions: Bool

        init(referenceDate: Date, timeZone: TimeZone) {
            self.referenceDate = referenceDate
            self.timeZone = timeZone
            let offset = timeZone.secondsFromGMT(for: referenceDate)
            self.refOffsetSeconds = offset
            self.refOffsetString = IOSSyslogNormalizer.formatOffset(secondsFromGMT: offset)
            self.hasDSTTransitions = timeZone.nextDaylightSavingTimeTransition(after: referenceDate) != nil
            var secs = time_t(floor(referenceDate.timeIntervalSince1970)) + offset
            var tm = Darwin.tm()
            gmtime_r(&secs, &tm)
            self.refYear = Int(tm.tm_year) + 1900
            self.refMonth = Int(tm.tm_mon) + 1
        }
    }

    /// Converts one `idevicesyslog --no-colors` line into an iOS NDJSON line accepted by `LogSlicer`.
    /// Returns `nil` for banners, blank lines, and non-matching lines.
    public static func normalizeLine(
        _ rawLine: String,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String? {
        let ctx = ReferenceContext(referenceDate: referenceDate, timeZone: timeZone)
        return normalizeLine(rawLine, context: ctx)
    }

    /// Normalizes a full multi-line `idevicesyslog` transcript into NDJSON.
    public static func normalize(
        contents: String,
        referenceDate: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let ctx = ReferenceContext(referenceDate: referenceDate, timeZone: timeZone)
        var result: [String] = []
        result.reserveCapacity(max(16, contents.utf8.count / 120))
        contents.enumerateLines { line, _ in
            if let normalized = normalizeLine(line, context: ctx) {
                result.append(normalized)
            }
        }
        return result.joined(separator: "\n")
    }

    private static func normalizeLine(_ rawLine: String, context ctx: ReferenceContext) -> String? {
        guard !rawLine.isEmpty else { return nil }
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("[connected:"),
              !trimmed.hasPrefix("[disconnected:") else {
            return nil
        }

        let nsLine = trimmed as NSString
        let range = NSRange(location: 0, length: nsLine.length)
        guard let match = lineRegex.firstMatch(in: trimmed, range: range), match.numberOfRanges == 12 else {
            return nil
        }

        let monthStr = nsLine.substring(with: match.range(at: 1))
        guard let month = months[monthStr],
              let day = Int(nsLine.substring(with: match.range(at: 2))),
              let hour = Int(nsLine.substring(with: match.range(at: 3))),
              let minute = Int(nsLine.substring(with: match.range(at: 4))),
              let second = Int(nsLine.substring(with: match.range(at: 5))) else {
            return nil
        }

        let message = nsLine.substring(with: match.range(at: 11)).trimmingCharacters(in: .whitespaces)
        guard !message.isEmpty else { return nil }

        let fracRange = match.range(at: 6)
        let fracRaw = fracRange.location != NSNotFound ? nsLine.substring(with: fracRange) : ""
        let micros = padMicros(fracRaw)

        let processName = nsLine.substring(with: match.range(at: 7))
        let subRange = match.range(at: 8)
        let subsystem = subRange.location != NSNotFound ? nsLine.substring(with: subRange) : ""
        let rawLevel = nsLine.substring(with: match.range(at: 10))

        guard let resolvedYear = resolveYear(
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            context: ctx
        ) else {
            return nil
        }

        let offsetString: String
        if !ctx.hasDSTTransitions {
            offsetString = ctx.refOffsetString
        } else {
            let secs = offsetSeconds(
                year: resolvedYear,
                month: month,
                day: day,
                hour: hour,
                minute: minute,
                second: second,
                context: ctx
            )
            offsetString = secs == ctx.refOffsetSeconds
                ? ctx.refOffsetString
                : formatOffset(secondsFromGMT: secs)
        }

        var out = String()
        out.reserveCapacity(128 + subsystem.utf8.count + processName.utf8.count + message.utf8.count)
        out.append("{\"timestamp\":\"")
        appendFourDigits(resolvedYear, to: &out)
        out.append("-")
        appendTwoDigits(month, to: &out)
        out.append("-")
        appendTwoDigits(day, to: &out)
        out.append(" ")
        appendTwoDigits(hour, to: &out)
        out.append(":")
        appendTwoDigits(minute, to: &out)
        out.append(":")
        appendTwoDigits(second, to: &out)
        out.append(".")
        out.append(micros)
        out.append(offsetString)
        out.append("\",\"messageType\":\"")
        appendEscapedJSON(mapLevel(rawLevel), to: &out)
        out.append("\",\"subsystem\":\"")
        appendEscapedJSON(subsystem, to: &out)
        out.append("\",\"processImagePath\":\"/")
        appendEscapedJSON(processName, to: &out)
        out.append("\",\"eventMessage\":\"")
        appendEscapedJSON(message, to: &out)
        out.append("\"}")
        return out
    }

    private static func padMicros(_ frac: String) -> String {
        let count = frac.utf8.count
        if count == 6 { return frac }
        if count > 6 { return String(frac.prefix(6)) }
        var s = frac
        s.reserveCapacity(6)
        for _ in count..<6 { s.append("0") }
        return s
    }

    private static func appendTwoDigits(_ value: Int, to out: inout String) {
        let v = max(0, min(99, value))
        let tens = Character(UnicodeScalar(48 + v / 10)!)
        let ones = Character(UnicodeScalar(48 + v % 10)!)
        out.append(tens)
        out.append(ones)
    }

    private static func appendFourDigits(_ value: Int, to out: inout String) {
        let v = max(0, min(9999, value))
        out.append(Character(UnicodeScalar(48 + (v / 1000) % 10)!))
        out.append(Character(UnicodeScalar(48 + (v / 100) % 10)!))
        out.append(Character(UnicodeScalar(48 + (v / 10) % 10)!))
        out.append(Character(UnicodeScalar(48 + v % 10)!))
    }

    private static func appendEscapedJSON(_ string: String, to out: inout String) {
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00..<0x20:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                out.append("\\u")
                for _ in hex.count..<4 { out.append("0") }
                out.append(hex)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
    }

    private static func mapLevel(_ raw: String) -> String {
        switch raw.lowercased() {
        case "notice": return "Default"
        case "error": return "Error"
        case "fault": return "Fault"
        case "debug": return "Debug"
        case "info": return "Info"
        case "warning", "warn": return "Warning"
        default: return raw
        }
    }

    private static func resolveYear(
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        context ctx: ReferenceContext
    ) -> Int? {
        let diff = month - ctx.refMonth
        if diff > 6 { return ctx.refYear - 1 }
        if diff < -6 { return ctx.refYear + 1 }
        if abs(diff) < 6 { return ctx.refYear }

        // Exact half-year boundary: pick the closest candidate year.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = ctx.timeZone
        var bestYear: Int?
        var bestDelta = Double.greatestFiniteMagnitude
        for candidateYear in (ctx.refYear - 1)...(ctx.refYear + 1) {
            var comps = DateComponents()
            comps.year = candidateYear
            comps.month = month
            comps.day = day
            comps.hour = hour
            comps.minute = minute
            comps.second = second
            comps.timeZone = ctx.timeZone
            guard let date = calendar.date(from: comps) else { continue }
            let delta = abs(date.timeIntervalSince(ctx.referenceDate))
            if delta < bestDelta {
                bestDelta = delta
                bestYear = candidateYear
            }
        }
        return bestYear
    }

    private static func offsetSeconds(
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int,
        second: Int,
        context ctx: ReferenceContext
    ) -> Int {
        var tm = Darwin.tm()
        tm.tm_year = Int32(year - 1900)
        tm.tm_mon = Int32(month - 1)
        tm.tm_mday = Int32(day)
        tm.tm_hour = Int32(hour)
        tm.tm_min = Int32(minute)
        tm.tm_sec = Int32(second)
        let localAsUTC = timegm(&tm)
        let approxEpoch = Double(localAsUTC - ctx.refOffsetSeconds)
        let firstOffset = ctx.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: approxEpoch))
        if firstOffset == ctx.refOffsetSeconds {
            return firstOffset
        }
        let refinedEpoch = Double(localAsUTC - firstOffset)
        return ctx.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: refinedEpoch))
    }

    private static func formatOffset(secondsFromGMT: Int) -> String {
        let sign = secondsFromGMT >= 0 ? "+" : "-"
        let absSeconds = abs(secondsFromGMT)
        let hours = absSeconds / 3600
        let minutes = (absSeconds % 3600) / 60
        return String(format: "%@%02d%02d", sign, hours, minutes)
    }
}
