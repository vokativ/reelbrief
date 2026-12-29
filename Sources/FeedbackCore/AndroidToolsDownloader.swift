import CryptoKit
import Foundation

public struct AndroidToolsDownloader: Sendable {
    public static let scrcpyVersion = "v5.2"

    #if arch(arm64)
    public static let archiveURL = URL(
        string: "https://github.com/Genymobile/scrcpy/releases/download/v5.2/scrcpy-macos-aarch64-v5.2.tar.gz"
    )!
    public static let archiveSHA256 = "d17e8898825532316eb8b15fb1cd2a2c23059d621b1d5ff5918469c7b2ecf454"
    public static let approximateDownloadMB = 13
    #else
    public static let archiveURL = URL(
        string: "https://github.com/Genymobile/scrcpy/releases/download/v5.2/scrcpy-macos-x86_64-v5.2.tar.gz"
    )!
    public static let archiveSHA256 = "52abe47b42f851d0514c123fee6973e7973603a4f9fa61edadc77aac710daecc"
    public static let approximateDownloadMB = 14
    #endif

    private static var applicationSupportDirectory: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    }

    public static var defaultToolsDirectory: URL {
        applicationSupportDirectory
            .appendingPathComponent("ReelBrief", isDirectory: true)
            .appendingPathComponent("tools", isDirectory: true)
            .appendingPathComponent("android", isDirectory: true)
    }

    public static func installedADBPath(in dir: URL = defaultToolsDirectory) -> String? {
        let path = dir.appendingPathComponent("adb").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    public static func installedScrcpyPath(in dir: URL = defaultToolsDirectory) -> String? {
        let path = dir.appendingPathComponent("scrcpy").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    public static func isInstalled(in dir: URL = defaultToolsDirectory) -> Bool {
        guard installedADBPath(in: dir) != nil,
              installedScrcpyPath(in: dir) != nil else {
            return false
        }
        let serverURL = dir.appendingPathComponent("scrcpy-server")
        let size = ((try? FileManager.default.attributesOfItem(atPath: serverURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        return size > 0
    }

    @discardableResult
    public static func verifySHA256(of fileURL: URL, expected: String) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let normalizedExpected = expected.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard digest == normalizedExpected else {
            throw FeedbackError.fileSystemError(
                "The downloaded Android helper did not match its safety checksum (expected \(normalizedExpected.prefix(12))…, got \(digest.prefix(12))…). It was discarded."
            )
        }
        return digest
    }

    /// Downloads the pinned self-contained scrcpy + adb archive, checks its SHA-256,
    /// extracts it into a staging folder, verifies the binaries, and swaps it into `directory`.
    public static func downloadAndInstall(
        to directory: URL = defaultToolsDirectory,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let fm = FileManager.default
        let parentDir = directory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempArchive = try await downloadWithProgress(url: archiveURL, progress: progress)
        defer { try? fm.removeItem(at: tempArchive) }

        try verifySHA256(of: tempArchive, expected: archiveSHA256)

        let stagingDir = parentDir.appendingPathComponent(".android-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", tempArchive.path, "--strip-components=1", "-C", stagingDir.path]
        tar.standardInput = FileHandle.nullDevice
        tar.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        tar.standardError = errPipe
        try tar.run()
        tar.waitUntilExit()

        guard tar.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw FeedbackError.fileSystemError(
                errText.isEmpty
                    ? "Could not unpack the Android helper archive."
                    : "Could not unpack the Android helper archive: \(errText)"
            )
        }

        // Ensure executable permissions on adb and scrcpy, and verify scrcpy-server is non-empty.
        for binaryName in ["adb", "scrcpy"] {
            let binURL = stagingDir.appendingPathComponent(binaryName)
            guard fm.fileExists(atPath: binURL.path) else {
                throw FeedbackError.fileSystemError("The Android helper archive was missing '\(binaryName)'.")
            }
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
        }
        let serverURL = stagingDir.appendingPathComponent("scrcpy-server")
        let serverSize = ((try? fm.attributesOfItem(atPath: serverURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        guard serverSize > 0 else {
            throw FeedbackError.fileSystemError("The Android helper archive was missing 'scrcpy-server'.")
        }

        // Atomic backup-and-swap so a partial failure never breaks an existing install.
        let backupDir = parentDir.appendingPathComponent(".android-backup-\(UUID().uuidString)", isDirectory: true)
        let hadExisting = fm.fileExists(atPath: directory.path)
        if hadExisting {
            try fm.moveItem(at: directory, to: backupDir)
        }
        do {
            try fm.moveItem(at: stagingDir, to: directory)
            if hadExisting {
                try? fm.removeItem(at: backupDir)
            }
        } catch {
            if hadExisting && !fm.fileExists(atPath: directory.path) {
                try? fm.moveItem(at: backupDir, to: directory)
            }
            throw error
        }

        progress?(1.0)
        return directory
    }

    private static func downloadWithProgress(
        url: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<URL, Error>?
            private var movedURL: URL?
            private var downloadError: Error?
            private let onProgress: (@Sendable (Double) -> Void)?

            init(continuation: CheckedContinuation<URL, Error>, onProgress: (@Sendable (Double) -> Void)?) {
                self.continuation = continuation
                self.onProgress = onProgress
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didWriteData bytesWritten: Int64,
                totalBytesWritten: Int64,
                totalBytesExpectedToWrite: Int64
            ) {
                guard totalBytesExpectedToWrite > 0 else { return }
                let ratio = min(0.99, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
                onProgress?(ratio)
            }

            func urlSession(
                _ session: URLSession,
                downloadTask: URLSessionDownloadTask,
                didFinishDownloadingTo location: URL
            ) {
                if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    lock.lock()
                    downloadError = FeedbackError.fileSystemError("Download failed (HTTP \(http.statusCode)).")
                    lock.unlock()
                    return
                }
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("reelbrief-android-\(UUID().uuidString).tar.gz")
                do {
                    try FileManager.default.moveItem(at: location, to: dest)
                    lock.lock()
                    movedURL = dest
                    lock.unlock()
                } catch {
                    lock.lock()
                    downloadError = error
                    lock.unlock()
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
                lock.lock()
                let cont = continuation
                continuation = nil
                let resultURL = movedURL
                let capturedError = downloadError ?? error
                lock.unlock()

                session.finishTasksAndInvalidate()
                guard let cont else { return }
                if let capturedError {
                    if let resultURL {
                        try? FileManager.default.removeItem(at: resultURL)
                    }
                    cont.resume(throwing: capturedError)
                } else if let resultURL {
                    cont.resume(returning: resultURL)
                } else {
                    cont.resume(throwing: FeedbackError.fileSystemError("The Android helper download did not produce a file."))
                }
            }
        }

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = Delegate(continuation: continuation, onProgress: progress)
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 300
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            let task = session.downloadTask(with: URLRequest(url: url))
            task.resume()
        }
    }
}
