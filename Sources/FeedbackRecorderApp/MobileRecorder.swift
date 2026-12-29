import AVFoundation
import Darwin
import FeedbackCore
import Foundation

struct MobileRecordingOutput: Sendable {
    let videoURL: URL
    let audioURL: URL?
    let logURL: URL?
    let logPlatform: DeviceLogPlatform
    let recordingStartEpoch: Double
    let sourceLabel: String
}

enum MobileRecorderError: LocalizedError {
    case alreadyRecording
    case notRecording
    case toolMissing(String)
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return "A mobile recording is already in progress."
        case .notRecording:
            return "No active mobile recording to stop."
        case .toolMissing(let detail):
            return detail
        case .captureFailed(let detail):
            return detail
        }
    }
}

@MainActor
final class MobileRecorder {
    private enum ActiveKind {
        case androidScrcpy(serial: String, adbPath: String)
        case androidScreenrecord(serial: String, adbPath: String, remotePath: String)
        case iosDevice(cmioUniqueID: String, udid: String?)
        case iosSimulator(udid: String)
    }

    private final class StderrBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func reset() {
            lock.lock()
            data.removeAll(keepingCapacity: false)
            lock.unlock()
        }

        func append(_ chunk: Data) {
            lock.lock()
            if data.count < 16_384 {
                data.append(chunk)
            }
            lock.unlock()
        }

        func lastLine() -> String {
            lock.lock()
            let raw = String(data: data, encoding: .utf8) ?? ""
            lock.unlock()
            let lines = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return lines.last ?? ""
        }
    }

    private var videoProcess: Process?
    private var videoErrorPipe: Pipe?
    private let videoStderr = StderrBuffer()
    private var iosCapture: IOSUSBCapture?
    private var logProcess: Process?
    private var logFileHandle: FileHandle?
    private var logPipeTask: Task<Void, Never>?
    private var audioRecorder: AVAudioRecorder?

    private var activeKind: ActiveKind?
    private var videoURL: URL?
    private var audioURL: URL?
    private var logURL: URL?
    private var logPlatform: DeviceLogPlatform = .androidLogcat
    private var recordingStartEpoch: Double = 0
    private var sourceLabel: String = ""

    var isRecording: Bool {
        videoProcess != nil || iosCapture != nil
    }

    @discardableResult
    func startRecording(source: CaptureSource, captureMic: Bool) async throws -> Double {
        guard !isRecording else {
            throw MobileRecorderError.alreadyRecording
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: Date())
        let tmpDir = FileManager.default.temporaryDirectory

        let outVideoURL = tmpDir.appendingPathComponent("reelbrief-mobile-\(stamp).mp4")
        let outAudioURL = tmpDir.appendingPathComponent("reelbrief-mic-\(stamp).wav")
        let outLogURL = tmpDir.appendingPathComponent("reelbrief-logs-\(stamp).log")
        try? FileManager.default.removeItem(at: outVideoURL)
        try? FileManager.default.removeItem(at: outAudioURL)
        try? FileManager.default.removeItem(at: outLogURL)

        var startEpoch = Date().timeIntervalSince1970
        var activeLogURL: URL? = outLogURL

        do {
            switch source {
            case .android(let serial, _):
                guard let adbPath = DeviceDiscovery.findADB() else {
                    throw MobileRecorderError.toolMissing("Android tool 'adb' was not found. Install Android Platform Tools or run 'brew install android-platform-tools'.")
                }

                // GUI apps launched from Finder/Spotlight get a minimal PATH that omits Homebrew and Android SDK.
                // Explicitly pass ADB and prepend those directories so scrcpy always finds adb.
                var env = ProcessInfo.processInfo.environment
                env["ADB"] = adbPath
                let adbDir = URL(fileURLWithPath: adbPath).deletingLastPathComponent().path
                let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
                let extraDirs = [adbDir, "/opt/homebrew/bin", "/usr/local/bin"]
                let mergedDirs = (extraDirs + existingPath.split(separator: ":").map(String.init))
                    .filter { !$0.isEmpty }
                var seen = Set<String>()
                env["PATH"] = mergedDirs.filter { seen.insert($0).inserted }.joined(separator: ":")

                let vProc = Process()
                let errPipe = Pipe()
                vProc.environment = env
                vProc.standardInput = FileHandle.nullDevice
                vProc.standardOutput = FileHandle.nullDevice
                vProc.standardError = errPipe

                let buffer = videoStderr
                buffer.reset()
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if !chunk.isEmpty {
                        buffer.append(chunk)
                    }
                }

                if let scrcpyPath = DeviceDiscovery.findScrcpy() {
                    let siblingServer = URL(fileURLWithPath: scrcpyPath)
                        .deletingLastPathComponent()
                        .appendingPathComponent("scrcpy-server")
                    if FileManager.default.fileExists(atPath: siblingServer.path) {
                        env["SCRCPY_SERVER_PATH"] = siblingServer.path
                        vProc.environment = env
                    }
                    vProc.executableURL = URL(fileURLWithPath: scrcpyPath)
                    vProc.arguments = [
                        "-s", serial,
                        "--no-window",
                        "--no-audio",
                        "--record", outVideoURL.path
                    ]
                    self.activeKind = .androidScrcpy(serial: serial, adbPath: adbPath)
                } else {
                    let remotePath = "/sdcard/reelbrief_\(stamp).mp4"
                    vProc.executableURL = URL(fileURLWithPath: adbPath)
                    vProc.arguments = ["-s", serial, "shell", "screenrecord", remotePath]
                    self.activeKind = .androidScreenrecord(serial: serial, adbPath: adbPath, remotePath: remotePath)
                }

                try vProc.run()
                self.videoProcess = vProc
                self.videoErrorPipe = errPipe
                self.logPlatform = .androidLogcat

                // Catch immediate launch failures (e.g. missing adb, dropped Wi-Fi link) before entering recording state.
                try? await Task.sleep(for: .milliseconds(350))
                if !vProc.isRunning {
                    let detail = readVideoStderr()
                    let message = detail.isEmpty
                        ? "Android recording stopped right after starting. Make sure your phone is unlocked and still connected."
                        : "Android recording could not start: \(detail)"
                    throw MobileRecorderError.captureFailed(message)
                }

                // Stream synchronized Android logcat
                startLogStream(
                    executable: adbPath,
                    arguments: ["-s", serial, "logcat", "-v", "epoch,usec", "-T", "1"],
                    outputURL: outLogURL
                )

            case .iosDevice(let cmioUniqueID, let udid, _):
                let capture = IOSUSBCapture()
                let firstFrameEpoch = try await capture.start(cmioUniqueID: cmioUniqueID, outputURL: outVideoURL)
                self.iosCapture = capture
                self.activeKind = .iosDevice(cmioUniqueID: cmioUniqueID, udid: udid)
                self.logPlatform = .iosNdjson
                startEpoch = firstFrameEpoch

                if let udid, let syslogPath = DeviceDiscovery.findIdeviceSyslog() {
                    startNormalizedIOSSyslogStream(
                        executable: syslogPath,
                        udid: udid,
                        outputURL: outLogURL,
                        referenceDate: Date(timeIntervalSince1970: firstFrameEpoch)
                    )
                } else {
                    activeLogURL = nil
                }

            case .iosSimulator(let udid, _):
                let xcrunPath = "/usr/bin/xcrun"
                guard FileManager.default.isExecutableFile(atPath: xcrunPath) else {
                    throw MobileRecorderError.toolMissing("Xcode Command Line Tools ('xcrun') are required to record the iOS Simulator.")
                }

                let vProc = Process()
                vProc.executableURL = URL(fileURLWithPath: xcrunPath)
                vProc.arguments = ["simctl", "io", udid, "recordVideo", "--codec=h264", "--force", outVideoURL.path]
                vProc.standardInput = FileHandle.nullDevice
                vProc.standardOutput = FileHandle.nullDevice
                vProc.standardError = FileHandle.nullDevice
                try vProc.run()

                self.videoProcess = vProc
                self.activeKind = .iosSimulator(udid: udid)
                self.logPlatform = .iosNdjson

                // Stream synchronized iOS Simulator unified logs
                startLogStream(
                    executable: xcrunPath,
                    arguments: ["simctl", "spawn", udid, "log", "stream", "--style", "ndjson"],
                    outputURL: outLogURL
                )

            case .desktop:
                throw MobileRecorderError.captureFailed("Desktop capture should use ScreenRecorder.")
            }

            // Start synchronized Mac microphone capture
            if captureMic {
                let settings: [String: Any] = [
                    AVFormatIDKey: Int(kAudioFormatLinearPCM),
                    AVSampleRateKey: 16000.0,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false
                ]
                let recorder = try AVAudioRecorder(url: outAudioURL, settings: settings)
                recorder.prepareToRecord()
                guard recorder.record() else {
                    throw MobileRecorderError.captureFailed("Could not start the microphone for this phone recording.")
                }
                self.audioRecorder = recorder
                self.audioURL = outAudioURL
            } else {
                self.audioRecorder = nil
                self.audioURL = nil
            }

            self.videoURL = outVideoURL
            self.logURL = activeLogURL
            self.recordingStartEpoch = startEpoch
            self.sourceLabel = source.sourceLabel
            return startEpoch
        } catch {
            // Never leave phone capture or log streaming orphaned if microphone setup or launch fails.
            await abortActiveCapture(tempFiles: [outVideoURL, outAudioURL, outLogURL])
            throw error
        }
    }

    func stopRecording() async throws -> MobileRecordingOutput {
        guard let kind = activeKind, let outVideoURL = videoURL else {
            throw MobileRecorderError.notRecording
        }

        let capturedAudioURL = audioURL
        let capturedLogURL = logURL
        let capturedPlatform = logPlatform
        var capturedStartEpoch = recordingStartEpoch
        let capturedSourceLabel = sourceLabel

        // Stop mic first
        audioRecorder?.stop()
        audioRecorder = nil

        // Stop log stream and allow pipe normalizer to flush briefly
        await stopLogStream()

        if case .iosDevice = kind, let capture = iosCapture {
            self.iosCapture = nil
            do {
                let result = try await capture.stop()
                capturedStartEpoch = result.firstFrameEpoch
            } catch {
                cleanupState()
                throw error
            }
        } else if let vProc = videoProcess {
            // Gracefully finalize video via SIGINT so MP4 moov atom is written cleanly
            let pid = vProc.processIdentifier
            if vProc.isRunning {
                kill(pid, SIGINT)
            }

            await Task.detached(priority: .userInitiated) {
                let deadline = Date().addingTimeInterval(6.0)
                while vProc.isRunning && Date() < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if vProc.isRunning {
                    vProc.terminate()
                    vProc.waitUntilExit()
                }
            }.value

            // If using adb shell screenrecord fallback, pull the file and ONLY delete it after verifying the copy.
            if case .androidScreenrecord(let serial, let adbPath, let remotePath) = kind {
                let pullSucceeded = await Task.detached(priority: .userInitiated) { () -> Bool in
                    // Give screenrecord a brief moment to flush on device
                    try? await Task.sleep(for: .milliseconds(500))
                    let pull = Process()
                    pull.executableURL = URL(fileURLWithPath: adbPath)
                    pull.arguments = ["-s", serial, "pull", remotePath, outVideoURL.path]
                    pull.standardInput = FileHandle.nullDevice
                    pull.standardOutput = FileHandle.nullDevice
                    pull.standardError = FileHandle.nullDevice
                    do {
                        try pull.run()
                        pull.waitUntilExit()
                    } catch {
                        return false
                    }

                    guard pull.terminationStatus == 0,
                          let attrs = try? FileManager.default.attributesOfItem(atPath: outVideoURL.path),
                          let size = attrs[.size] as? NSNumber,
                          size.int64Value > 0 else {
                        return false
                    }

                    let rm = Process()
                    rm.executableURL = URL(fileURLWithPath: adbPath)
                    rm.arguments = ["-s", serial, "shell", "rm", "-f", remotePath]
                    rm.standardInput = FileHandle.nullDevice
                    rm.standardOutput = FileHandle.nullDevice
                    rm.standardError = FileHandle.nullDevice
                    try? rm.run()
                    rm.waitUntilExit()
                    return true
                }.value

                if !pullSucceeded {
                    cleanupState()
                    throw MobileRecorderError.captureFailed("Could not copy the recording from your Android phone. The video was left safely on the phone at \(remotePath).")
                }
            }
        } else {
            cleanupState()
            throw MobileRecorderError.notRecording
        }

        let failureDetail = readVideoStderr()
        cleanupState()

        guard FileManager.default.fileExists(atPath: outVideoURL.path) else {
            // Avoid leaving orphaned mic/log temp files behind when no video was produced.
            if let capturedAudioURL { try? FileManager.default.removeItem(at: capturedAudioURL) }
            if let capturedLogURL { try? FileManager.default.removeItem(at: capturedLogURL) }
            let detail = failureDetail.isEmpty
                ? "Could not save the mobile screen recording. Make sure the phone or simulator stayed unlocked and connected."
                : "Could not save the mobile screen recording: \(failureDetail)"
            throw MobileRecorderError.captureFailed(detail)
        }

        let validLogURL: URL?
        if let capturedLogURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: capturedLogURL.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 0 {
            validLogURL = capturedLogURL
        } else {
            validLogURL = nil
        }

        return MobileRecordingOutput(
            videoURL: outVideoURL,
            audioURL: capturedAudioURL,
            logURL: validLogURL,
            logPlatform: capturedPlatform,
            recordingStartEpoch: capturedStartEpoch,
            sourceLabel: capturedSourceLabel
        )
    }

    private func abortActiveCapture(tempFiles: [URL]) async {
        audioRecorder?.stop()
        audioRecorder = nil

        await stopLogStream()

        if let capture = iosCapture {
            self.iosCapture = nil
            capture.abort()
        }

        if let vProc = videoProcess {
            self.videoProcess = nil
            if vProc.isRunning {
                kill(vProc.processIdentifier, SIGINT)
                await Task.detached(priority: .utility) {
                    let deadline = Date().addingTimeInterval(2.0)
                    while vProc.isRunning && Date() < deadline {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    if vProc.isRunning {
                        vProc.terminate()
                        vProc.waitUntilExit()
                    }
                }.value
            }
        }

        for url in tempFiles {
            try? FileManager.default.removeItem(at: url)
        }
        cleanupState()
    }

    private func startLogStream(executable: String, arguments: [String], outputURL: URL) {
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: outputURL) else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = handle
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
            self.logProcess = proc
            self.logFileHandle = handle
        } catch {
            try? handle.close()
        }
    }

    private func startNormalizedIOSSyslogStream(
        executable: String,
        udid: String,
        outputURL: URL,
        referenceDate: Date
    ) {
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        guard let fileHandle = try? FileHandle(forWritingTo: outputURL) else { return }

        let outPipe = Pipe()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = ["-u", udid, "--no-colors"]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            try? fileHandle.close()
            try? outPipe.fileHandleForReading.close()
            try? outPipe.fileHandleForWriting.close()
            return
        }

        // Close parent's write end so EOF arrives cleanly when idevicesyslog terminates.
        try? outPipe.fileHandleForWriting.close()
        self.logProcess = proc
        self.logFileHandle = fileHandle

        let readHandle = outPipe.fileHandleForReading
        let timeZone = TimeZone.current
        self.logPipeTask = Task.detached(priority: .utility) {
            var remainder = Data()
            let newlineByte: UInt8 = 0x0A
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty { break }
                remainder.append(chunk)
                while let nlIndex = remainder.firstIndex(of: newlineByte) {
                    let lineData = remainder.subdata(in: remainder.startIndex..<nlIndex)
                    remainder.removeSubrange(remainder.startIndex...nlIndex)
                    if let rawLine = String(data: lineData, encoding: .utf8),
                       let ndjson = IOSSyslogNormalizer.normalizeLine(
                           rawLine,
                           referenceDate: referenceDate,
                           timeZone: timeZone
                       ),
                       let outData = (ndjson + "\n").data(using: .utf8) {
                        try? fileHandle.write(contentsOf: outData)
                    }
                }
            }
            if !remainder.isEmpty,
               let rawLine = String(data: remainder, encoding: .utf8),
               let ndjson = IOSSyslogNormalizer.normalizeLine(
                   rawLine,
                   referenceDate: referenceDate,
                   timeZone: timeZone
               ),
               let outData = (ndjson + "\n").data(using: .utf8) {
                try? fileHandle.write(contentsOf: outData)
            }
            try? readHandle.close()
            try? fileHandle.close()
        }
    }

    private func stopLogStream() async {
        let lProc = logProcess
        logProcess = nil
        if let lProc, lProc.isRunning {
            lProc.terminate()
        }
        if let task = logPipeTask {
            logPipeTask = nil
            await task.value
        } else {
            try? logFileHandle?.close()
        }
        logFileHandle = nil
    }

    private func readVideoStderr() -> String {
        if let pipe = videoErrorPipe {
            pipe.fileHandleForReading.readabilityHandler = nil
            let tail = pipe.fileHandleForReading.availableData
            if !tail.isEmpty {
                videoStderr.append(tail)
            }
        }
        return videoStderr.lastLine()
    }

    private func cleanupState() {
        if let pipe = videoErrorPipe {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        videoErrorPipe = nil
        videoStderr.reset()
        videoProcess = nil
        iosCapture = nil
        logProcess = nil
        logFileHandle = nil
        logPipeTask = nil
        activeKind = nil
        videoURL = nil
        audioURL = nil
        logURL = nil
    }
}
