import AVFoundation
import Foundation
#if canImport(Speech)
import Speech
#endif

/// Result of turning the recording's audio into words.
public struct TranscriptionOutput: Sendable {
    public let words: [TranscriptWord]
    public let engineName: String
    public let languageIdentifier: String?
}

/// Picks and runs a speech-to-text engine.
/// Default: Apple's built-in on-device speech (macOS 26+, nothing to install). Fallback: whisper.cpp.
public enum SpeechTranscription {

    /// True when Apple's on-device SpeechTranscriber can run on this Mac.
    public static var isAppleSpeechAvailable: Bool {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            return SpeechTranscriber.isAvailable
        }
        #endif
        return false
    }

    /// Languages Apple's on-device speech engine can transcribe (empty before macOS 26).
    public static func appleSupportedLanguages() async -> [Locale] {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            return await SpeechTranscriber.supportedLocales
        }
        #endif
        return []
    }

    /// Whether the Apple engine supports `languageIdentifier` (nil = the Mac's language).
    public static func appleSupports(languageIdentifier: String?) async -> Bool {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            guard SpeechTranscriber.isAvailable else { return false }
            let locale = languageIdentifier.map { Locale(identifier: $0) } ?? Locale.current
            return await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil
        }
        #endif
        return false
    }

    public static func transcribe(
        audioURL: URL,
        engine: TranscriptionEngine,
        languageIdentifier: String?,
        vocabularyHints: [String],
        whisperPath: String,
        whisperModelURL: URL?,
        workingDir: URL,
        onPreparing: (@Sendable () -> Void)? = nil
    ) async throws -> TranscriptionOutput {
        let useApple: Bool
        switch engine {
        case .apple:
            guard isAppleSpeechAvailable else {
                throw FeedbackError.speechUnavailable("Apple's built-in speech recognition needs macOS 26 or later.")
            }
            useApple = true
        case .whisper:
            useApple = false
        case .automatic:
            useApple = await appleSupports(languageIdentifier: languageIdentifier)
        }

        // Always work from one mixed 16 kHz mono WAV (screen recordings can hold separate mic + system audio tracks)
        let wavURL = workingDir.appendingPathComponent("audio.wav")
        if !FileManager.default.fileExists(atPath: wavURL.path) {
            try await MediaReader.extractAudioWAV(from: audioURL, to: wavURL)
        }

        if useApple {
            #if canImport(Speech)
            if #available(macOS 26.0, *) {
                return try await AppleSpeechEngine.transcribe(
                    audioURL: wavURL,
                    languageIdentifier: languageIdentifier,
                    vocabularyHints: vocabularyHints,
                    onPreparing: onPreparing
                )
            }
            #endif
        }

        // whisper.cpp fallback
        let modelURL = whisperModelURL ?? ModelDownloader.resolveModelURL()
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw FeedbackError.missingModel(modelURL)
        }
        let languageCode = languageIdentifier.map { Locale(identifier: $0).language.languageCode?.identifier ?? $0 }
        let words = try await WhisperRunner.transcribeWords(
            wavURL: wavURL,
            modelURL: modelURL,
            whisperPath: whisperPath,
            workingDir: workingDir,
            languageCode: languageCode,
            prompt: vocabularyHints.isEmpty ? nil : vocabularyHints.joined(separator: ", ")
        )
        return TranscriptionOutput(words: words, engineName: "whisper.cpp (\(modelURL.lastPathComponent))", languageIdentifier: languageCode)
    }
}

#if canImport(Speech)
@available(macOS 26.0, *)
enum AppleSpeechEngine {
    static func transcribe(
        audioURL: URL,
        languageIdentifier: String?,
        vocabularyHints: [String],
        onPreparing: (@Sendable () -> Void)?
    ) async throws -> TranscriptionOutput {
        let requested = languageIdentifier.map { Locale(identifier: $0) } ?? Locale.current
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw FeedbackError.speechUnavailable("Apple's speech engine does not support \(requested.identifier).")
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: [.audioTimeRange]
        )

        // The language model is managed by macOS (shared by all apps). Download it once if needed.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onPreparing?()
            try await request.downloadAndInstall()
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: audioURL)
        } catch {
            throw FeedbackError.mediaFailed("Could not open the audio: \(error.localizedDescription)")
        }

        let context = AnalysisContext()
        let hints = vocabularyHints.filter { !$0.isEmpty }
        if !hints.isEmpty {
            context.contextualStrings[.general] = hints
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        if !hints.isEmpty {
            try? await analyzer.setContext(context)
        }

        let collector = Task { () throws -> [TranscriptWord] in
            var words: [TranscriptWord] = []
            for try await result in transcriber.results {
                let text = result.text
                for run in text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let piece = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !piece.isEmpty else { continue }
                    words.append(TranscriptWord(startSec: range.start.seconds, endSec: range.end.seconds, text: piece))
                }
            }
            return words
        }

        do {
            if let lastSample = try await analyzer.analyzeSequence(from: audioFile) {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw FeedbackError.speechUnavailable(error.localizedDescription)
        }

        let words = try await collector.value.sorted { $0.startSec < $1.startSec }
        return TranscriptionOutput(words: words, engineName: "Apple on-device speech", languageIdentifier: locale.identifier)
    }
}
#endif
