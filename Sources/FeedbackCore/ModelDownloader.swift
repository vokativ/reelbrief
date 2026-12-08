import CryptoKit
import Foundation

public struct ModelDownloader: Sendable {
    public static let defaultModelName = "ggml-base.en.bin"
    public static let defaultModelDownloadURL = URL(
        string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
    )!

    /// Small "silence detector" model. whisper.cpp uses it to skip silence, which keeps word times accurate.
    /// It is optional: transcription works without it, just with rougher word timing.
    public static let vadModelName = "ggml-silero-v5.1.2.bin"
    public static let vadModelDownloadURL = URL(
        string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin"
    )!
    public static let vadModelSHA256 = "29940d98d42b91fbd05ce489f3ecf7c72f0a42f027e4875919a28fb4c04ea2cf"

    private static var applicationSupportDirectory: URL {
        FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    }

    public static var defaultModelsDirectory: URL {
        applicationSupportDirectory
            .appendingPathComponent("ReelBrief", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    public static var defaultModelURL: URL {
        defaultModelsDirectory.appendingPathComponent(defaultModelName)
    }

    /// Legacy model location from before the ReelBrief rename.
    public static var legacyModelsDirectory: URL {
        applicationSupportDirectory
            .appendingPathComponent("FeedbackRecorder", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    public static var legacyModelURL: URL {
        legacyModelsDirectory.appendingPathComponent(defaultModelName)
    }

    /// The silence detector always lives in the default models folder, even when a custom voice model is used.
    public static var defaultVADModelURL: URL {
        defaultModelsDirectory.appendingPathComponent(vadModelName)
    }

    public static func isVADModelInstalled(at url: URL = defaultVADModelURL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return ((attrs?[.size] as? NSNumber)?.int64Value ?? 0) > 0
    }

    private static func isValidModelFile(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        // ggml-base.en.bin is ~148 MB; any valid whisper model is > 1 MB
        return size > 1_000_000
    }

    /// Resolves the model URL to use: explicit override if given, else `ReelBrief/models`, else legacy `FeedbackRecorder/models` fallback.
    public static func resolveModelURL(preferred: URL? = nil) -> URL {
        if let preferred {
            return preferred
        }
        if isValidModelFile(at: defaultModelURL) {
            return defaultModelURL
        }
        if isValidModelFile(at: legacyModelURL) {
            return legacyModelURL
        }
        return defaultModelURL
    }

    public static func isModelInstalled(at url: URL = defaultModelURL) -> Bool {
        if isValidModelFile(at: url) {
            return true
        }
        if url.standardizedFileURL == defaultModelURL.standardizedFileURL {
            return isValidModelFile(at: legacyModelURL)
        }
        return false
    }

    /// Downloads the voice model if missing, then also fetches the optional silence detector.
    /// A silence detector failure never throws: transcription just runs without it.
    public static func ensureModelInstalled(
        at destinationURL: URL = defaultModelURL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let modelURL = try await ensureVoiceModelInstalled(at: destinationURL, progress: progress)
        await ensureVADModelInstalled()
        return modelURL
    }

    /// Downloads the silence detector if missing and checks its SHA-256 before moving it into place.
    /// Returns whether it is installed afterwards. Never throws.
    @discardableResult
    public static func ensureVADModelInstalled(at destinationURL: URL = defaultVADModelURL) async -> Bool {
        if isVADModelInstalled(at: destinationURL) {
            return true
        }
        let directory = destinationURL.deletingLastPathComponent()
        let tempDestination = directory.appendingPathComponent(".\(destinationURL.lastPathComponent).download")
        defer { try? FileManager.default.removeItem(at: tempDestination) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: tempDestination)

            // Short timeout: this file is under 1 MB, so a slow network should not hold up transcription.
            let request = URLRequest(url: vadModelDownloadURL, timeoutInterval: 20)
            let (tempFileURL, response) = try await URLSession.shared.download(for: request)
            if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
                try? FileManager.default.removeItem(at: tempFileURL)
                throw FeedbackError.fileSystemError("HTTP \(httpResponse.statusCode)")
            }
            try FileManager.default.moveItem(at: tempFileURL, to: tempDestination)

            let digest = SHA256.hash(data: try Data(contentsOf: tempDestination, options: .mappedIfSafe))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            guard hex == vadModelSHA256 else {
                throw FeedbackError.fileSystemError("checksum did not match")
            }

            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.moveItem(at: tempDestination, to: destinationURL)
            return true
        } catch {
            FileHandle.standardError.write(Data(
                "[reelbrief] Could not download the silence detector (word timing may be less exact): \(error.localizedDescription)\n".utf8
            ))
            return false
        }
    }

    private static func ensureVoiceModelInstalled(
        at destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> URL {
        if isValidModelFile(at: destinationURL) {
            progress?(1.0)
            return destinationURL
        }

        // If migrating from legacy FeedbackRecorder location, copy into ReelBrief/models without re-downloading.
        if destinationURL.standardizedFileURL == defaultModelURL.standardizedFileURL,
           isValidModelFile(at: legacyModelURL) {
            let directory = destinationURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if (try? FileManager.default.copyItem(at: legacyModelURL, to: destinationURL)) != nil {
                progress?(1.0)
                return destinationURL
            }
            progress?(1.0)
            return legacyModelURL
        }

        let directory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempDestination = directory.appendingPathComponent(".\(destinationURL.lastPathComponent).download")
        try? FileManager.default.removeItem(at: tempDestination)

        let (tempFileURL, response) = try await URLSession.shared.download(from: defaultModelDownloadURL)
        if let httpResponse = response as? HTTPURLResponse, !(200...299).contains(httpResponse.statusCode) {
            try? FileManager.default.removeItem(at: tempFileURL)
            throw FeedbackError.fileSystemError(
                "Failed to download Whisper model (HTTP \(httpResponse.statusCode))"
            )
        }

        try FileManager.default.moveItem(at: tempFileURL, to: tempDestination)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.moveItem(at: tempDestination, to: destinationURL)
        progress?(1.0)
        return destinationURL
    }
}
