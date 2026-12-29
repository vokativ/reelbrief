import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation

final class IOSUSBCapture: @unchecked Sendable {
    private static let enableLock = NSLock()
    private nonisolated(unsafe) static var didEnableScreenCapture = false

    static func enableScreenCaptureDevices() {
        enableLock.lock()
        defer { enableLock.unlock() }
        guard !didEnableScreenCapture else { return }

        var prop = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        let status = CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &prop,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &allow
        )
        if status == noErr {
            didEnableScreenCapture = true
        }
    }

    private final class Worker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        let queue = DispatchQueue(label: "com.reelbrief.iosusb.writer")
        let outputURL: URL
        private lazy var ciContext = CIContext(options: nil)

        private var session: AVCaptureSession?
        private var writer: AVAssetWriter?
        private var writerInput: AVAssetWriterInput?
        private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
        private var canvasWidth: Int = 0
        private var canvasHeight: Int = 0
        private var sessionStarted = false
        private var isStopping = false
        private var firstFrameEpoch: Double?
        private var lastPTS: CMTime = .invalid
        private var frameCount = 0
        private var writerError: Error?
        private var firstFrameContinuation: CheckedContinuation<Double, Error>?

        init(outputURL: URL) {
            self.outputURL = outputURL
            super.init()
        }

        func start(cmioUniqueID: String) async throws -> Double {
            IOSUSBCapture.enableScreenCaptureDevices()

            guard let device = AVCaptureDevice(uniqueID: cmioUniqueID),
                  device.modelID == "iOS Device",
                  device.isConnected else {
                throw MobileRecorderError.captureFailed("Could not find the selected iPhone. Make sure it is plugged in and unlocked, then try again.")
            }

            try? FileManager.default.removeItem(at: outputURL)

            let captureSession = AVCaptureSession()
            captureSession.beginConfiguration()

            let input: AVCaptureDeviceInput
            do {
                input = try AVCaptureDeviceInput(device: device)
            } catch {
                throw MobileRecorderError.captureFailed("Could not connect to the iPhone screen (\(error.localizedDescription)). Make sure your Mac is trusted on the phone and try again.")
            }

            guard captureSession.canAddInput(input) else {
                throw MobileRecorderError.captureFailed("Could not add the iPhone screen to the recording session.")
            }
            captureSession.addInput(input)

            let videoOutput = AVCaptureVideoDataOutput()
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
            videoOutput.setSampleBufferDelegate(self, queue: queue)

            guard captureSession.canAddOutput(videoOutput) else {
                throw MobileRecorderError.captureFailed("Could not prepare video capture for the iPhone screen.")
            }
            captureSession.addOutput(videoOutput)
            captureSession.commitConfiguration()

            let assetWriter: AVAssetWriter
            do {
                assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
            } catch {
                throw MobileRecorderError.captureFailed("Could not create the video file for the iPhone recording.")
            }

            queue.sync {
                self.session = captureSession
                self.writer = assetWriter
                self.isStopping = false
                self.sessionStarted = false
                self.firstFrameEpoch = nil
                self.writerError = nil
                self.frameCount = 0
                self.lastPTS = .invalid
            }

            captureSession.startRunning()

            do {
                return try await waitForFirstFrame(timeout: 5.0)
            } catch {
                captureSession.stopRunning()
                queue.sync {
                    self.isStopping = true
                    self.writer?.cancelWriting()
                    self.resetLocked()
                }
                try? FileManager.default.removeItem(at: outputURL)
                throw error
            }
        }

        private func waitForFirstFrame(timeout: TimeInterval) async throws -> Double {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    if let epoch = self.firstFrameEpoch {
                        continuation.resume(returning: epoch)
                        return
                    }
                    if let err = self.writerError {
                        continuation.resume(throwing: err)
                        return
                    }
                    self.firstFrameContinuation = continuation
                    self.queue.asyncAfter(deadline: .now() + timeout) {
                        guard let pending = self.firstFrameContinuation else { return }
                        self.firstFrameContinuation = nil
                        pending.resume(throwing: MobileRecorderError.captureFailed(
                            "No picture arrived from the iPhone. Unlock the phone, keep it awake, and make sure QuickTime Player isn't using it."
                        ))
                    }
                }
            }
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard !isStopping else { return }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
            let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
            guard srcWidth > 0, srcHeight > 0 else { return }

            if !sessionStarted {
                guard let writer else { return }
                let videoSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: srcWidth,
                    AVVideoHeightKey: srcHeight,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: 8_000_000,
                        AVVideoExpectedSourceFrameRateKey: 30,
                        AVVideoAllowFrameReorderingKey: false
                    ]
                ]
                let vi = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
                vi.expectsMediaDataInRealTime = true

                let adaptorAttrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: srcWidth,
                    kCVPixelBufferHeightKey as String: srcHeight
                ]
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: vi,
                    sourcePixelBufferAttributes: adaptorAttrs
                )

                guard writer.canAdd(vi) else {
                    failStartLocked(MobileRecorderError.captureFailed("Could not configure the iPhone video recorder."))
                    return
                }
                writer.add(vi)
                guard writer.startWriting() else {
                    let msg = writer.error?.localizedDescription ?? "unknown error"
                    failStartLocked(MobileRecorderError.captureFailed("Could not start writing the iPhone video (\(msg))."))
                    return
                }
                writer.startSession(atSourceTime: pts)
                self.writerInput = vi
                self.pixelBufferAdaptor = adaptor
                self.canvasWidth = srcWidth
                self.canvasHeight = srcHeight
                self.sessionStarted = true
                let epoch = Date().timeIntervalSince1970
                self.firstFrameEpoch = epoch
                if let pending = self.firstFrameContinuation {
                    self.firstFrameContinuation = nil
                    pending.resume(returning: epoch)
                }
            }

            guard let vi = writerInput, let adaptor = pixelBufferAdaptor, vi.isReadyForMoreMediaData else {
                return
            }

            // Cap encoding at ~30 fps to halve CPU and file size on 60 fps screens while keeping slight 30 fps jitter.
            if lastPTS.isValid {
                let delta = CMTimeSubtract(pts, lastPTS).seconds
                if delta.isFinite && delta >= 0 && delta < (1.0 / 33.0) {
                    return
                }
            }

            let bufferToAppend: CVPixelBuffer
            if srcWidth == canvasWidth && srcHeight == canvasHeight {
                bufferToAppend = pixelBuffer
            } else if let fitted = makeFittedPixelBuffer(from: pixelBuffer, adaptor: adaptor) {
                bufferToAppend = fitted
            } else {
                return
            }

            if adaptor.append(bufferToAppend, withPresentationTime: pts) {
                lastPTS = pts
                frameCount += 1
            } else if writerError == nil {
                writerError = writer?.error
            }
        }

        private func makeFittedPixelBuffer(
            from source: CVPixelBuffer,
            adaptor: AVAssetWriterInputPixelBufferAdaptor
        ) -> CVPixelBuffer? {
            guard let pool = adaptor.pixelBufferPool else { return nil }
            var destination: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess,
                  let destBuffer = destination else {
                return nil
            }

            let srcImage = CIImage(cvPixelBuffer: source)
            let srcExtent = srcImage.extent
            guard srcExtent.width > 0, srcExtent.height > 0 else { return nil }

            let dstW = CGFloat(canvasWidth)
            let dstH = CGFloat(canvasHeight)
            let scale = min(dstW / srcExtent.width, dstH / srcExtent.height)
            let scaledW = srcExtent.width * scale
            let scaledH = srcExtent.height * scale
            let offsetX = (dstW - scaledW) * 0.5
            let offsetY = (dstH - scaledH) * 0.5

            let scaled = srcImage
                .transformed(by: CGAffineTransform(translationX: -srcExtent.minX, y: -srcExtent.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

            let background = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            let composited = scaled.composited(over: background)
            ciContext.render(composited, to: destBuffer)
            return destBuffer
        }

        private func failStartLocked(_ error: Error) {
            writerError = error
            isStopping = true
            if let pending = firstFrameContinuation {
                firstFrameContinuation = nil
                pending.resume(throwing: error)
            }
        }

        func stop() async throws -> (outputURL: URL, firstFrameEpoch: Double) {
            let activeSession = queue.sync { () -> AVCaptureSession? in
                self.isStopping = true
                return self.session
            }
            activeSession?.stopRunning()

            let (writerToFinish, inputToFinish, didStart, epoch, existingError) = queue.sync {
                (self.writer, self.writerInput, self.sessionStarted, self.firstFrameEpoch, self.writerError)
            }

            guard didStart, let writerToFinish else {
                queue.sync {
                    writerToFinish?.cancelWriting()
                    self.resetLocked()
                }
                throw existingError ?? MobileRecorderError.captureFailed("No video frames were captured from the iPhone.")
            }

            inputToFinish?.markAsFinished()
            await withCheckedContinuation { continuation in
                writerToFinish.finishWriting {
                    continuation.resume()
                }
            }

            let finalError = writerToFinish.error ?? existingError
            queue.sync { self.resetLocked() }

            if let finalError {
                throw MobileRecorderError.captureFailed("Could not finish saving the iPhone video (\(finalError.localizedDescription)).")
            }

            let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                throw MobileRecorderError.captureFailed("The iPhone video file was empty. Make sure the phone stayed unlocked while recording.")
            }

            return (outputURL: outputURL, firstFrameEpoch: epoch ?? Date().timeIntervalSince1970)
        }

        func abort() {
            let activeSession = queue.sync { () -> AVCaptureSession? in
                self.isStopping = true
                if let pending = self.firstFrameContinuation {
                    self.firstFrameContinuation = nil
                    pending.resume(throwing: CancellationError())
                }
                return self.session
            }
            activeSession?.stopRunning()
            queue.sync {
                self.writer?.cancelWriting()
                self.resetLocked()
            }
            try? FileManager.default.removeItem(at: outputURL)
        }

        private func resetLocked() {
            session = nil
            writer = nil
            writerInput = nil
            pixelBufferAdaptor = nil
            sessionStarted = false
            firstFrameEpoch = nil
            lastPTS = .invalid
        }
    }

    private var worker: Worker?

    func start(cmioUniqueID: String, outputURL: URL) async throws -> Double {
        let newWorker = Worker(outputURL: outputURL)
        self.worker = newWorker
        do {
            return try await newWorker.start(cmioUniqueID: cmioUniqueID)
        } catch {
            self.worker = nil
            throw error
        }
    }

    func stop() async throws -> (outputURL: URL, firstFrameEpoch: Double) {
        guard let active = worker else {
            throw MobileRecorderError.notRecording
        }
        self.worker = nil
        return try await active.stop()
    }

    func abort() {
        let active = worker
        worker = nil
        active?.abort()
    }
}
