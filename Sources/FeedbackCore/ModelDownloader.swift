import Foundation

public struct ModelDownloader: Sendable {
    public static let defaultModelName = "ggml-base.en.bin"
    public static let defaultModelDownloadURL = URL(
        string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin"
    )!

    public static var defaultModelsDirectory: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("FeedbackRecorder", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    public static var defaultModelURL: URL {
        defaultModelsDirectory.appendingPathComponent(defaultModelName)
    }

    public static func isModelInstalled(at url: URL = defaultModelURL) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        // ggml-base.en.bin is ~148 MB; any valid whisper model is > 1 MB
        return size > 1_000_000
    }

    public static func ensureModelInstalled(
        at destinationURL: URL = defaultModelURL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        if isModelInstalled(at: destinationURL) {
            progress?(1.0)
            return destinationURL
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
