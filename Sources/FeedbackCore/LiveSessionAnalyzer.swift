import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

#if canImport(Speech)
import Speech
#endif

/// Does the slow parts of processing WHILE recording, so the brief is ready a moment after Stop:
/// - keeps a tiny thumbnail of the screen every `interval` seconds (the same "screen change" scan that
///   otherwise decodes the whole video after recording),
/// - streams the microphone into Apple's on-device speech engine (macOS 26+).
///
/// Feed it the sample buffers ScreenCaptureKit delivers. Everything here is best effort: whatever isn't
/// available live (no speech engine for the language, a missing model, an error) is simply done after
/// recording, the way it always was.
public final class LiveSessionAnalyzer: @unchecked Sendable {
    public struct Results: Sendable {
        /// Screen thumbnails on a fixed time grid (seconds from the start of the recording). Empty = none.
        public let frames: [LumaFrame]
        /// Words heard from the microphone, or nil when live speech wasn't available.
        public let transcript: TranscriptionOutput?
    }

    private let lock = NSLock()
    private let interval: Double

    // Clock: ScreenCaptureKit timestamps are host time. `startHost` = host time of video time 0.
    private var startHost: Double?

    // Video slots (in host time until we know startHost)
    private var firstSlotHost: Double?
    private var nextSlotHost: Double = 0
    private var previousFrame: LumaFrame?
    private var slots: [LumaFrame] = []
    private var slotOffsets: [Double] = []
    private var lastFrameHost: Double?

    // Speech
    private var speechTask: Task<Bool, Never>?
    private var speechFailed = false
    private var pendingMic: [CMSampleBuffer] = []
    private var speech: AnyObject?   // LiveSpeech (macOS 26+)

    public init(interval: Double = 0.25) {
        self.interval = interval
    }

    /// The moment video time 0 was recorded (ScreenCaptureKit's "recording started" callback).
    public func setRecordingStart(_ date: Date) {
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        lock.withLock {
            startHost = hostNow - Date().timeIntervalSince(date)
            flushPendingLocked()
        }
    }

    /// Same, as host-clock seconds (tests).
    func setRecordingStart(hostSeconds: Double) {
        lock.withLock {
            startHost = hostSeconds
            flushPendingLocked()
        }
    }

    // MARK: Video

    /// Call for every screen sample buffer (any thread). Cheap: a 160×90 box-average per frame.
    public func appendVideo(_ sample: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { return }  // idle frames have none
        let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        guard pts.isFinite else { return }
        let thumb = Self.thumbnail(of: pixelBuffer)

        lock.withLock {
            if firstSlotHost == nil {
                firstSlotHost = pts
                nextSlotHost = pts
            }
            // Slots up to this frame show the previous frame (the screen until this one appeared)
            if let previousFrame {
                while nextSlotHost < pts - 1e-6 {
                    slots.append(previousFrame)
                    slotOffsets.append(nextSlotHost)
                    nextSlotHost += interval
                }
            }
            previousFrame = thumb
            lastFrameHost = pts
        }
    }

    // MARK: Speech

    /// Starts live speech recognition in the background and returns at once. Microphone audio that
    /// arrives while the engine is getting ready is kept and fed in as soon as it is, so no words are lost.
    public func beginSpeech(languageIdentifier: String?, vocabularyHints: [String]) {
        lock.withLock {
            guard speechTask == nil else { return }
            speechTask = Task { [weak self] () -> Bool in
                #if canImport(Speech)
                if #available(macOS 26.0, *),
                   let live = await LiveSpeech.make(languageIdentifier: languageIdentifier, vocabularyHints: vocabularyHints) {
                    self?.lock.withLock {
                        self?.speech = live
                        self?.flushPendingLocked()
                    }
                    return true
                }
                #endif
                self?.lock.withLock {
                    self?.speechFailed = true
                    self?.pendingMic.removeAll()
                }
                return false
            }
        }
    }

    /// Same, but waits and says whether live speech is running (false = it will be done after recording).
    public func startSpeech(languageIdentifier: String?, vocabularyHints: [String]) async -> Bool {
        beginSpeech(languageIdentifier: languageIdentifier, vocabularyHints: vocabularyHints)
        return await lock.withLock { speechTask }?.value ?? false
    }

    /// Call for every microphone sample buffer (any thread).
    public func appendMicrophone(_ sample: CMSampleBuffer) {
        lock.withLock {
            guard speechTask != nil, !speechFailed else { return }
            guard pendingMic.count < Self.maxPendingMic else { return }
            pendingMic.append(sample)
            flushPendingLocked()
        }
    }

    /// ~2 minutes of 10 ms microphone buffers. If the engine is still not ready by then, it gives up
    /// live and the whole recording is transcribed afterwards.
    private static let maxPendingMic = 12_000

    /// Feeds queued microphone audio to the engine once both it and the recording clock are ready.
    /// Called with `lock` held, so buffers go in strictly in order.
    private func flushPendingLocked() {
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            guard let live = speech as? LiveSpeech, let start = startHost, !pendingMic.isEmpty else { return }
            for sample in pendingMic {
                let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if pts.isFinite { live.append(sample, atRecordingTime: pts - start) }
            }
            pendingMic.removeAll(keepingCapacity: true)
        }
        #endif
    }

    // MARK: Finish

    /// Stops listening and returns what was gathered. `durationSec` = length of the recorded video.
    public func finish(durationSec: Double) async -> Results {
        var transcript: TranscriptionOutput?
        #if canImport(Speech)
        if #available(macOS 26.0, *) {
            _ = await lock.withLock { speechTask }?.value
            let live = lock.withLock { () -> LiveSpeech? in
                flushPendingLocked()
                return speech as? LiveSpeech
            }
            transcript = await live?.finish()
        }
        #endif
        return Results(frames: frames(durationSec: durationSec), transcript: transcript)
    }

    /// The thumbnails as recording-relative frames on a fixed grid, like `MediaReader.scanLuma` makes.
    func frames(durationSec: Double) -> [LumaFrame] {
        lock.withLock {
            guard let start = startHost, let first = firstSlotHost, let last = previousFrame else { return [] }
            var result: [LumaFrame] = []
            result.reserveCapacity(slots.count + 8)
            for (frame, host) in zip(slots, slotOffsets) {
                let t = host - start
                if t >= -interval / 2 { result.append(frame.withTime(max(0, t))) }
            }
            // The rest of the recording shows the last frame
            var host = nextSlotHost
            let endHost = start + max(durationSec, (lastFrameHost ?? first) - start)
            while host <= endHost - 0.05 || result.isEmpty {
                result.append(last.withTime(max(0, host - start)))
                host += interval
            }
            return result
        }
    }

    /// 160×90 brightness + colourfulness thumbnail, from BGRA (ScreenCaptureKit's default) or 420 YCbCr.
    static func thumbnail(of buffer: CVPixelBuffer) -> LumaFrame {
        if CVPixelBufferIsPlanar(buffer) {
            return MediaReader.downsample(buffer, width: LumaFrame.defaultWidth, height: LumaFrame.defaultHeight)
        }
        return downsampleBGRA(buffer, width: LumaFrame.defaultWidth, height: LumaFrame.defaultHeight)
    }

    /// Same measures as `MediaReader.downsample` (BT.709 full-range Y, |Cb|+|Cr|), from BGRA pixels.
    static func downsampleBGRA(_ buffer: CVPixelBuffer, width: Int, height: Int) -> LumaFrame {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        var luma = [UInt8](repeating: 0, count: width * height)
        var chroma = [UInt8](repeating: 0, count: width * height)
        guard let base = CVPixelBufferGetBaseAddress(buffer) else {
            return LumaFrame(timeSec: 0, width: width, height: height, pixels: luma, chroma: chroma)
        }
        let srcW = CVPixelBufferGetWidth(buffer)
        let srcH = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let src = base.assumingMemoryBound(to: UInt8.self)
        let taps = 4
        for dy in 0..<height {
            let y0 = dy * srcH / height
            let y1 = max(y0 + 1, (dy + 1) * srcH / height)
            for dx in 0..<width {
                let x0 = dx * srcW / width
                let x1 = max(x0 + 1, (dx + 1) * srcW / width)
                var ySum = 0.0
                var cSum = 0.0
                for ty in 0..<taps {
                    let sy = min(srcH - 1, y0 + (y1 - y0) * ty / taps)
                    let row = src + sy * stride
                    for tx in 0..<taps {
                        let sx = min(srcW - 1, x0 + (x1 - x0) * tx / taps)
                        let p = row + sx * 4
                        let b = Double(p[0]), g = Double(p[1]), r = Double(p[2])
                        let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                        ySum += y
                        cSum += abs((b - y) / 1.8556) + abs((r - y) / 1.5748)
                    }
                }
                let n = Double(taps * taps)
                luma[dy * width + dx] = UInt8(min(255, max(0, ySum / n)))
                chroma[dy * width + dx] = UInt8(min(255, cSum / n))
            }
        }
        return LumaFrame(timeSec: 0, width: width, height: height, pixels: luma, chroma: chroma)
    }
}

#if canImport(Speech)
/// Streams microphone audio into SpeechAnalyzer while recording.
@available(macOS 26.0, *)
private final class LiveSpeech: @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let collector: Task<[TranscriptWord], any Error>
    private let localeIdentifier: String
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var converterSourceFormat: AVAudioFormat?
    private var fedAnything = false
    /// Next timestamp, in output samples. The analyzer needs strictly increasing, non-overlapping input.
    private var outputCursor: Int64?

    private init(analyzer: SpeechAnalyzer, format: AVAudioFormat, input: AsyncStream<AnalyzerInput>.Continuation,
                 collector: Task<[TranscriptWord], any Error>, localeIdentifier: String) {
        self.analyzer = analyzer
        self.format = format
        self.input = input
        self.collector = collector
        self.localeIdentifier = localeIdentifier
    }

    static func make(languageIdentifier: String?, vocabularyHints: [String]) async -> LiveSpeech? {
        guard SpeechTranscriber.isAvailable else { return nil }
        let requested = languageIdentifier.map { Locale(identifier: $0) } ?? Locale.current
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                            attributeOptions: [.audioTimeRange])
        // If macOS still has to download the language model, don't make the recording wait:
        // the speech is transcribed after recording instead (which downloads it).
        if (try? await AssetInventory.assetInstallationRequest(supporting: [transcriber])) != nil {
            return nil
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let hints = vocabularyHints.filter { !$0.isEmpty }
        if !hints.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = hints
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
            try await analyzer.prepareToAnalyze(in: format)
            try await analyzer.start(inputSequence: stream)
        } catch {
            collector.cancel()
            return nil
        }
        return LiveSpeech(analyzer: analyzer, format: format, input: continuation, collector: collector,
                          localeIdentifier: locale.identifier)
    }

    /// Converts one microphone buffer to the analyzer's format and queues it at its place in the recording.
    func append(_ sample: CMSampleBuffer, atRecordingTime time: Double) {
        guard time >= 0, let pcm = Self.pcmBuffer(from: sample) else { return }
        lock.lock()
        defer { lock.unlock() }
        if converterSourceFormat != pcm.format {
            converter = AVAudioConverter(from: pcm.format, to: format)
            converterSourceFormat = pcm.format
        }
        guard let converter else { return }
        let ratio = format.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return pcm
        }
        guard error == nil, out.frameLength > 0 else { return }
        // Keep a sample-exact clock; only jump ahead when the microphone really skipped (> 0.1 s gap)
        let rate = format.sampleRate
        let wanted = Int64((time * rate).rounded())
        var start = outputCursor ?? wanted
        if wanted > start + Int64(rate * 0.1) { start = wanted }
        outputCursor = start + Int64(out.frameLength)
        input.yield(AnalyzerInput(buffer: out, bufferStartTime: CMTime(value: start, timescale: CMTimeScale(rate))))
        fedAnything = true
    }

    func finish() async -> TranscriptionOutput? {
        input.finish()
        let fed = lock.withLock { fedAnything }
        do {
            if fed {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let words = try await collector.value.sorted { $0.startSec < $1.startSec }
            guard fed else { return nil }
            return TranscriptionOutput(
                words: words,
                engineName: "Apple on-device speech (live)",
                languageIdentifier: localeIdentifier
            )
        } catch {
            collector.cancel()
            return nil
        }
    }

    private static func pcmBuffer(from sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return nil }
        var streamDescription = asbd.pointee
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
#endif
