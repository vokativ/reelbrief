import Foundation

public struct ModelDownloader: Sendable {
    public static let defaultModelName = "ggml-base.en.bin"
    public static let defaultModelDownloadURL = URL(
        string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
    )!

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

    public static func ensureModelInstalled(
        at destinationURL: URL = defaultModelURL,
        progress: (@Sendable (Double) -> Void)? = nil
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
