import AVFoundation
import CoreGraphics
import Foundation

public final class SessionProcessor: Sendable {
    public init() {}

    public func process(
        config: ProcessingConfig,
        onProgress: (@Sendable (ProcessingStage) -> Void)? = nil
    ) async throws -> SessionResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: config.videoURL.path) else {
            throw FeedbackError.videoNotFound(config.videoURL)
        }

        let feedbackRoot = config.projectDirectory.appendingPathComponent("feedback", isDirectory: true)
        try fm.createDirectory(at: feedbackRoot, withIntermediateDirectories: true)
        try MarkdownReportWriter.ensureGitIgnore(in: feedbackRoot)

        let now = Date()
        let startedAt = try await Self.recordingStart(config: config, now: now)
        let sessionId = Self.makeSessionId(date: startedAt)
        let sessionDir = Self.uniqueDirectory(feedbackRoot.appendingPathComponent(sessionId, isDirectory: true))
        let screenshotsDir = sessionDir.appendingPathComponent("screenshots", isDirectory: true)
        try fm.createDirectory(at: screenshotsDir, withIntermediateDirectories: true)

        let tempWorkDir = fm.temporaryDirectory.appendingPathComponent("reelbrief-work-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempWorkDir) }

        // 1. Duration
        onProgress?(.extractingAudio)
        let durationSec = try await MediaReader.duration(of: config.videoURL)

        // 2. Speech -> words (Apple on-device speech, or Whisper)
        let audioSourceURL = config.separateAudioURL ?? config.videoURL
        let speechSource: SpeechTrackSource = config.separateAudioURL == nil ? config.speechTracks : .importedFile
        var words: [TranscriptWord] = []
        var engineName: String?
        var languageUsed: String?
        if let live = config.liveTranscript, !live.words.isEmpty {
            // Transcribed while recording
            words = live.words
            engineName = live.engineName
            languageUsed = live.languageIdentifier
        } else if await MediaReader.hasSpeechAudio(audioSourceURL, source: speechSource) {
            onProgress?(.transcribing)
            // Decoded here, with the rule above, so only the voice track is read; transcribe() reuses this file
            try await MediaReader.extractAudioWAV(
                from: audioSourceURL,
                to: tempWorkDir.appendingPathComponent("audio.wav"),
                source: speechSource
            )
            let output = try await SpeechTranscription.transcribe(
                audioURL: audioSourceURL,
                engine: config.engine,
                languageIdentifier: config.languageIdentifier,
                vocabularyHints: vocabulary(for: config),
                whisperPath: config.whisperPath,
                whisperModelURL: config.modelPath,
                workingDir: tempWorkDir,
                onPreparing: { onProgress?(.preparingSpeech) }
            )
            words = output.words
            engineName = output.engineName
            languageUsed = output.languageIdentifier
        }

        // 3. Flags (hotkey/button + spoken "flag this"), clicks, notes
        let (voiceFlagTimes, spokenWords) = NoteSegmenter.extractVoiceFlags(from: words)
        // Android scrcpy stops writing frames when the screen is static at the end of a recording,
        // so spoken words and flags can legitimately extend past `durationSec`.
        let maxTimelineSec = max(durationSec, spokenWords.last?.endSec ?? 0) + 2.0
        var events = config.eventLog?.events ?? []
        events += voiceFlagTimes.map { SessionEvent(timeSec: $0, kind: .flag, flagSource: .voice) }
        events = events
            .filter { event in
                if event.kind == .flag {
                    return event.timeSec >= 0 && event.timeSec <= maxTimelineSec
                }
                return event.timeSec >= 0 && event.timeSec <= durationSec + 1
            }
            .sorted { $0.timeSec < $1.timeSec }
        let flagTimes = events.filter { $0.kind == .flag }.map(\.timeSec)

        let sentences = NoteSegmenter.sentences(from: spokenWords)
        var notes = NoteSegmenter.buildNotes(sentences: sentences, flagTimes: flagTimes)
        NoteSegmenter.attachSteps(to: &notes, events: events)

        // 4. Scan the whole video once for screen changes
        let lumaFrames: [LumaFrame]
        if let live = config.liveFrames, live.count >= 2 {
            // Scanned while recording
            lumaFrames = live
        } else {
            onProgress?(.scanningVideo)
            lumaFrames = try await MediaReader.scanLuma(
                from: config.videoURL,
                interval: VisualTimeline.sampleInterval(forDuration: durationSec)
            )
        }
        let transitions = VisualTimeline.detectTransitions(in: lumaFrames, sensitivity: config.sensitivity)
        let contentBounds = ImageDiff.contentBounds(of: lumaFrames)
        let clickSpace: CGSize? = {
            if let w = config.eventLog?.videoWidth, let h = config.eventLog?.videoHeight, w > 0, h > 0 {
                return CGSize(width: w, height: h)
            }
            return nil
        }()
        let geometry = ShotRenderer.Geometry(content: contentBounds, clickSpaceSize: clickSpace)

        // 5. Choose and render the pictures for each note
        let plans = ShotPlanner.plan(
            notes: notes,
            transitions: transitions,
            clicks: events.filter { $0.kind == .click },
            durationSec: durationSec
        )

        let parsedDeviceLogs: [DeviceLogEntry]
        if let logURL = config.deviceLogURL, let platform = config.deviceLogPlatform, fm.fileExists(atPath: logURL.path) {
            parsedDeviceLogs = (try? LogSlicer.parse(url: logURL, platform: platform, recordingStartEpoch: config.recordingStartEpoch)) ?? []
        } else {
            parsedDeviceLogs = []
        }

        let frameExtractor = MediaReader.makeFrameExtractor(for: config.videoURL)
        var lastScreen: (luma: LumaFrame, path: String)?
        for noteIdx in notes.indices {
            onProgress?(.analyzingFrames(current: noteIdx + 1, total: notes.count))
            let plan = plans[noteIdx]
            let neededTimes = Array(Set(plan.flatMap { [$0.timeSec] + ($0.beforeTimeSec.map { [$0] } ?? []) })).sorted()
            let frames = try await frameExtractor.frames(at: neededTimes)

            var shots: [FeedbackShot] = []
            let letters = Array("abcdefghijklmnopqrstuvwxyz")
            for (shotIdx, planned) in plan.enumerated() {
                let currentLuma = VisualTimeline.frame(at: planned.timeSec, in: lumaFrames)

                // Same screen as the previous picture and nothing new to point at: reuse that image
                if planned.kind == .still, planned.reason == .context, planned.click == nil,
                   let previous = lastScreen, let currentLuma,
                   !ImageDiff.isVisualChange(ImageDiff.computeDiff(previous.luma, currentLuma), sensitivity: config.sensitivity) {
                    shots.append(FeedbackShot(
                        kind: .still,
                        reason: .context,
                        timeSec: planned.timeSec,
                        imagePath: previous.path,
                        reusesEarlierImage: true
                    ))
                    continue
                }

                guard frames[planned.timeSec] != nil else { continue }
                let stem = String(format: "%02d%@", notes[noteIdx].index, String(letters[min(shotIdx, letters.count - 1)]))
                let shot = try ShotRenderer.render(
                    plan: planned,
                    fileStem: stem,
                    frames: frames,
                    geometry: geometry,
                    outputDirectory: screenshotsDir
                )
                shots.append(shot)
                if let currentLuma {
                    lastScreen = (currentLuma, shot.contextImagePath ?? shot.imagePath)
                }
            }
            notes[noteIdx].shots = shots

            if !parsedDeviceLogs.isEmpty {
                let anchor = plan.first?.timeSec ?? notes[noteIdx].endSec
                let sliced = LogSlicer.slice(entries: parsedDeviceLogs, around: anchor)
                notes[noteIdx].logSnippet = sliced.isEmpty ? nil : sliced
            }
        }

        // 6. Reports
        onProgress?(.writingReport)
        let isoFormatter = ISO8601DateFormatter()
        isoFormatter.formatOptions = [.withInternetDateTime]
        let metadata = SessionMetadata(
            sessionId: sessionDir.lastPathComponent,
            createdAt: isoFormatter.string(from: now),
            durationSec: durationSec,
            sensitivity: config.sensitivity,
            notes: notes,
            words: words,
            rawTranscript: sentences.map { TranscriptSegment(startSec: $0.startSec, endSec: $0.endSec, text: $0.text) },
            events: events,
            sourceLabel: config.sourceLabel,
            transcriptionEngine: engineName,
            transcriptionLanguage: languageUsed
        )
        let reportPaths = try MarkdownReportWriter.writeReports(
            metadata: metadata,
            sessionDirectory: sessionDir,
            feedbackRootDirectory: feedbackRoot
        )

        // 7. Keep or delete the raw recording
        onProgress?(.cleaningUp)
        if config.keepRawVideo {
            try await Self.keepRecording(config: config, sessionDirectory: sessionDir, words: words)
        } else {
            try? fm.removeItem(at: config.videoURL)
            if let separateAudio = config.separateAudioURL {
                try? fm.removeItem(at: separateAudio)
            }
            if let logURL = config.deviceLogURL {
                try? fm.removeItem(at: logURL)
            }
        }

        return SessionResult(
            sessionDirectory: sessionDir,
            latestSymlinkURL: reportPaths.latestSymlink,
            feedbackMarkdownURL: reportPaths.feedbackMD,
            transcriptMarkdownURL: reportPaths.transcriptMD,
            sessionJSONURL: reportPaths.sessionJSON,
            screenshotsDirectory: screenshotsDir,
            metadata: metadata
        )
    }

    // MARK: - Prompt

    /// The prompt the user pastes into their AI coding assistant.
    public static func agentPrompt(for projectDirectory: URL) -> String {
        agentPrompt(sessionDirectory: projectDirectory.appendingPathComponent("feedback/latest"))
    }

    /// The prompt for one specific brief folder (`…/feedback/<date>`).
    public static func agentPrompt(sessionDirectory: URL) -> String {
        let latestDir = sessionDirectory.path
        let imageCount = (try? SessionMetadata.load(from: sessionDirectory.appendingPathComponent("session.json")))?.imageCount ?? 0
        let readLine = imageCount > MarkdownReportWriter.manyPicturesThreshold
            ? "Read my app feedback in `\(latestDir)/FEEDBACK.md`. It has \(imageCount) pictures (in `\(latestDir)/screenshots/`): open each note's pictures when you work on that note, not all at once."
            : "Read my app feedback in `\(latestDir)/FEEDBACK.md` and open every image it links (they are in `\(latestDir)/screenshots/`)."
        return """
        \(readLine)

        Before changing any code:
        1. Turn the notes into a numbered issue list: short title, where in the app, what happened vs. what I expected, steps to reproduce (use the recorded clicks), and a severity guess. One problem per issue. Keep ideas separate from bugs and skip narration.
        2. Show me the list and ask about anything unclear.

        Then fix the issues one at a time, 🚩 flagged notes first, and tell me how you checked each fix.

        Housekeeping, do it silently: `transcript.md` and `session.json` in the same folder have the full transcript and raw data. The `feedback/` folder (recordings, screenshots, transcripts) must never be committed. ReelBrief puts a `.gitignore` in it for that. If this project is a git repository, check once (`git check-ignore` on FEEDBACK.md); only if it is NOT ignored, add `feedback/` to the project's `.gitignore` (and untrack anything already committed from it) and tell me. If it's already ignored or this isn't a git repository, skip this and don't mention it.
        """
    }

    // MARK: - Helpers

    private func vocabulary(for config: ProcessingConfig) -> [String] {
        var hints = config.vocabularyHints
        hints.append(config.projectDirectory.lastPathComponent)
        if let events = config.eventLog?.events {
            hints += events.compactMap(\.appName)
        }
        var seen = Set<String>()
        return hints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count < 40 && seen.insert($0.lowercased()).inserted }
            .prefix(20)
            .map { $0 }
    }

    /// Puts the recording (and the microphone track, if it was recorded apart) into the brief folder.
    /// The user's files are never dropped: the audio is only deleted once it is inside the combined video,
    /// and the video is only reported as kept when it really is in the folder (otherwise this throws).
    static func keepRecording(config: ProcessingConfig, sessionDirectory: URL, words: [TranscriptWord]) async throws {
        let fm = FileManager.default
        let sessionId = sessionDirectory.lastPathComponent
        // Named after the moment Record was pressed, so a copied video still says what it is
        let videoExt = config.videoURL.pathExtension.isEmpty ? "mp4" : config.videoURL.pathExtension
        let keptURL = sessionDirectory.appendingPathComponent(videoFileName(sessionId: sessionId, ext: videoExt))
        var finalURL = keptURL

        if let separateAudio = config.separateAudioURL, fm.fileExists(atPath: separateAudio.path) {
            // .mov holds the uncompressed microphone track without re-encoding the video
            let muxedURL = keptURL.deletingPathExtension().appendingPathExtension("mov")
            do {
                try await mux(videoURL: config.videoURL, audioURL: separateAudio, to: muxedURL)
                finalURL = muxedURL
                try? fm.removeItem(at: config.videoURL)
                try? fm.removeItem(at: separateAudio)
            } catch {
                // Could not combine them: keep both files as they are, side by side
                try? fm.removeItem(at: muxedURL)
                try moveOrCopy(config.videoURL, to: keptURL)
                let audioExt = separateAudio.pathExtension.isEmpty ? "m4a" : separateAudio.pathExtension
                let audioKept = uniqueFileURL(sessionDirectory.appendingPathComponent("ReelBrief_\(sessionId)-microphone.\(audioExt)"))
                // If even this fails, the audio stays where it is
                try? moveOrCopy(separateAudio, to: audioKept)
            }
        } else {
            try moveOrCopy(config.videoURL, to: keptURL)
        }

        if config.writeSubtitles {
            // Subtitles for players, YouTube or an AI summary of the whole video
            try? SubtitleWriter.write(words: words, nextTo: finalURL)
        }
    }

    /// Moves a file; if that fails (another disk, say), copies it and removes the original. Throws if neither works.
    private static func moveOrCopy(_ source: URL, to destination: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: source, to: destination)
        } catch {
            try fm.copyItem(at: source, to: destination)
            try? fm.removeItem(at: source)
        }
    }

    /// `url` if nothing is there yet, otherwise `<name>-2.<ext>`, `-3`, ... the first free one.
    public static func uniqueFileURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            let candidate = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// Combines a silent screen video with a separately recorded microphone track (phone/simulator mode).
    public static func mux(videoURL: URL, audioURL: URL, to outputURL: URL) async throws {
        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        guard let sourceVideo = try await videoAsset.loadTracks(withMediaType: .video).first,
              let sourceAudio = try await audioAsset.loadTracks(withMediaType: .audio).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw FeedbackError.mediaFailed("Could not combine video and microphone audio")
        }
        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let length = CMTimeMinimum(videoDuration, audioDuration)
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: sourceVideo, at: .zero)
        try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: sourceAudio, at: .zero)
        videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw FeedbackError.mediaFailed("Could not create video export")
        }
        try? FileManager.default.removeItem(at: outputURL)
        try await export.export(to: outputURL, as: .mov)
    }

    /// `ReelBrief_<yyyy-MM-dd_HH-mm-ss>.<ext>`, the same stem as the brief folder.
    public static func videoFileName(sessionId: String, ext: String) -> String {
        "ReelBrief_\(sessionId).\(ext)"
    }

    /// The kept video in a brief folder, if there is one (also finds older `recording.*` names).
    public static func keptVideo(in sessionDirectory: URL) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["mp4", "mov", "mkv", "webm"].contains($0.pathExtension.lowercased()) }
            .first { $0.lastPathComponent.hasPrefix("ReelBrief_") || $0.lastPathComponent.hasPrefix("recording.") }
    }

    /// Record was pressed at: given by the app, or the video's last write time minus its length.
    static func recordingStart(config: ProcessingConfig, now: Date) async throws -> Date {
        if let given = config.recordingStartedAt { return given }
        let values = try? config.videoURL.resourceValues(forKeys: [.contentModificationDateKey])
        if let modified = values?.contentModificationDate,
           let duration = try? await MediaReader.duration(of: config.videoURL), duration > 0 {
            let start = modified.addingTimeInterval(-duration)
            if start <= now { return start }
        }
        return now
    }

    public static func makeSessionId(date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    private static func uniqueDirectory(_ url: URL) -> URL {
        var candidate = url
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }
}
