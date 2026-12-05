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
        case iosSimulator(udid: String)
    }

    private var videoProcess: Process?
    private var logProcess: Process?
    private var logFileHandle: FileHandle?
    private var audioRecorder: AVAudioRecorder?

    private var activeKind: ActiveKind?
    private var videoURL: URL?
    private var audioURL: URL?
    private var logURL: URL?
    private var logPlatform: DeviceLogPlatform = .androidLogcat
    private var recordingStartEpoch: Double = 0
    private var sourceLabel: String = ""

    var isRecording: Bool {
        videoProcess != nil
    }

    func startRecording(source: CaptureSource, captureMic: Bool) async throws {
        guard videoProcess == nil else {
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

        let startEpoch = Date().timeIntervalSince1970

        switch source {
        case .android(let serial, _):
            guard let adbPath = DeviceDiscovery.findADB() else {
                throw MobileRecorderError.toolMissing("Android tool 'adb' was not found. Install Android Platform Tools or run 'brew install android-platform-tools'.")
            }

            let vProc = Process()
            vProc.standardInput = FileHandle.nullDevice
            vProc.standardOutput = FileHandle.nullDevice
            vProc.standardError = FileHandle.nullDevice

            if let scrcpyPath = DeviceDiscovery.findScrcpy() {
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
            self.logPlatform = .androidLogcat

            // Stream synchronized Android logcat
            startLogStream(
                executable: adbPath,
                arguments: ["-s", serial, "logcat", "-v", "epoch,usec", "-T", "1"],
                outputURL: outLogURL
            )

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
            recorder.record()
            self.audioRecorder = recorder
            self.audioURL = outAudioURL
        } else {
            self.audioRecorder = nil
            self.audioURL = nil
        }

        self.videoURL = outVideoURL
        self.logURL = outLogURL
        self.recordingStartEpoch = startEpoch
        self.sourceLabel = source.sourceLabel
    }

    func stopRecording() async throws -> MobileRecordingOutput {
        guard let vProc = videoProcess,
              let kind = activeKind,
              let outVideoURL = videoURL else {
            throw MobileRecorderError.notRecording
        }

        let capturedAudioURL = audioURL
        let capturedLogURL = logURL
        let capturedPlatform = logPlatform
        let capturedStartEpoch = recordingStartEpoch
        let capturedSourceLabel = sourceLabel

        // Stop mic first
        audioRecorder?.stop()
        audioRecorder = nil

        // Stop log stream
        if let lProc = logProcess {
            if lProc.isRunning {
                lProc.terminate()
            }
            logProcess = nil
        }
        try? logFileHandle?.close()
        logFileHandle = nil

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

        // If using adb shell screenrecord fallback, pull the file from the phone
        if case .androidScreenrecord(let serial, let adbPath, let remotePath) = kind {
            await Task.detached(priority: .userInitiated) {
                // Give screenrecord a brief moment to flush on device
                try? await Task.sleep(for: .milliseconds(500))
                let pull = Process()
                pull.executableURL = URL(fileURLWithPath: adbPath)
                pull.arguments = ["-s", serial, "pull", remotePath, outVideoURL.path]
                pull.standardInput = FileHandle.nullDevice
                pull.standardOutput = FileHandle.nullDevice
                pull.standardError = FileHandle.nullDevice
                try? pull.run()
                pull.waitUntilExit()

                let rm = Process()
                rm.executableURL = URL(fileURLWithPath: adbPath)
                rm.arguments = ["-s", serial, "shell", "rm", "-f", remotePath]
                rm.standardInput = FileHandle.nullDevice
                rm.standardOutput = FileHandle.nullDevice
                rm.standardError = FileHandle.nullDevice
                try? rm.run()
                rm.waitUntilExit()
            }.value
        }

        cleanupState()

        guard FileManager.default.fileExists(atPath: outVideoURL.path) else {
            throw MobileRecorderError.captureFailed("Could not save the mobile screen recording. Make sure the phone or simulator stayed unlocked.")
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

    private func cleanupState() {
        videoProcess = nil
        activeKind = nil
        videoURL = nil
        audioURL = nil
        logURL = nil
    }
}
