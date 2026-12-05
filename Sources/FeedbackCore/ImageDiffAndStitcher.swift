import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ImageDiffScore: Sendable, Equatable {
    public let meanDiff: Double
    public let maxTileDiff: Double
    public let maxTileChangedFraction: Double

    public init(meanDiff: Double, maxTileDiff: Double, maxTileChangedFraction: Double) {
        self.meanDiff = meanDiff
        self.maxTileDiff = maxTileDiff
        self.maxTileChangedFraction = maxTileChangedFraction
    }
}

public struct FrameComparisonResult: Sendable {
    public let hasVisualChange: Bool
    public let diffScore: ImageDiffScore
    public let beforeFrame: CandidateFrame?
    public let afterFrame: CandidateFrame

    public init(
        hasVisualChange: Bool,
        diffScore: ImageDiffScore,
        beforeFrame: CandidateFrame?,
        afterFrame: CandidateFrame
    ) {
        self.hasVisualChange = hasVisualChange
        self.diffScore = diffScore
        self.beforeFrame = beforeFrame
        self.afterFrame = afterFrame
    }
}

public enum ImageDiffAndStitcher {
    private static let sampleWidth = 320
    private static let sampleHeight = 180
    private static let gridCols = 8
    private static let gridRows = 6
    private static let perPixelDeltaThreshold = 18 // out of 255 (~7% luma change)

    public static func loadCGImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw FeedbackError.imageProcessingFailed("Could not decode image at \(url.path)")
        }
        return image
    }

    public static func savePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw FeedbackError.imageProcessingFailed("Could not create PNG destination at \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw FeedbackError.imageProcessingFailed("Failed to write PNG at \(url.path)")
        }
    }

    /// Downsamples image to 320x180 8-bit grayscale luma bytes for fast, noise-tolerant comparison (~57 KB).
    public static func lumaBuffer(for image: CGImage) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: sampleWidth * sampleHeight)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: &buffer,
            width: sampleWidth,
            height: sampleHeight,
            bitsPerComponent: 8,
            bytesPerRow: sampleWidth,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            throw FeedbackError.imageProcessingFailed("Could not create grayscale CGContext")
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: sampleWidth, height: sampleHeight))
        return buffer
    }

    public static func computeDiff(lhs: CGImage, rhs: CGImage) throws -> ImageDiffScore {
        let bufA = try lumaBuffer(for: lhs)
        let bufB = try lumaBuffer(for: rhs)
        return computeDiff(lumaA: bufA, lumaB: bufB)
    }

    public static func computeDiff(lumaA: [UInt8], lumaB: [UInt8]) -> ImageDiffScore {
        let count = sampleWidth * sampleHeight
        precondition(lumaA.count == count && lumaB.count == count)

        var totalAbsDiff: Int = 0
        for i in 0..<count {
            totalAbsDiff += abs(Int(lumaA[i]) - Int(lumaB[i]))
        }
        let meanDiff = Double(totalAbsDiff) / (Double(count) * 255.0)

        let tileW = sampleWidth / gridCols
        let tileH = sampleHeight / gridRows
        let tilePixels = tileW * tileH

        var bestTileDiff = 0.0
        var bestTileChangedFraction = 0.0

        for row in 0..<gridRows {
            let yStart = row * tileH
            let yEnd = yStart + tileH
            for col in 0..<gridCols {
                let xStart = col * tileW
                let xEnd = xStart + tileW

                var tileDiffSum = 0
                var changedPixels = 0
                for y in yStart..<yEnd {
                    let rowOffset = y * sampleWidth
                    for x in xStart..<xEnd {
                        let idx = rowOffset + x
                        let d = abs(Int(lumaA[idx]) - Int(lumaB[idx]))
                        tileDiffSum += d
                        if d > perPixelDeltaThreshold {
                            changedPixels += 1
                        }
                    }
                }

                let tileMean = Double(tileDiffSum) / (Double(tilePixels) * 255.0)
                let changedFrac = Double(changedPixels) / Double(tilePixels)

                if tileMean > bestTileDiff {
                    bestTileDiff = tileMean
                    bestTileChangedFraction = changedFrac
                }
            }
        }

        return ImageDiffScore(
            meanDiff: meanDiff,
            maxTileDiff: bestTileDiff,
            maxTileChangedFraction: bestTileChangedFraction
        )
    }

    public static func isVisualChange(_ score: ImageDiffScore, sensitivity: DiffSensitivity) -> Bool {
        if score.meanDiff >= sensitivity.meanDiffThreshold {
            return true
        }
        if score.maxTileDiff >= sensitivity.maxTileDiffThreshold
            && score.maxTileChangedFraction >= sensitivity.minChangedTileFraction {
            return true
        }
        return false
    }

    /// Evaluates candidate frames `[t-6s, t-3s, t-1s, t]` and decides whether a real UI change occurred.
    public static func analyzeCandidates(
        _ candidates: [CandidateFrame],
        sensitivity: DiffSensitivity
    ) throws -> FrameComparisonResult {
        guard let last = candidates.last else {
            throw FeedbackError.imageProcessingFailed("No candidate frames available for analysis")
        }
        if candidates.count == 1 {
            return FrameComparisonResult(
                hasVisualChange: false,
                diffScore: ImageDiffScore(meanDiff: 0, maxTileDiff: 0, maxTileChangedFraction: 0),
                beforeFrame: nil,
                afterFrame: last
            )
        }

        let buffers: [[UInt8]] = try candidates.map { candidate in
            try autoreleasepool {
                let img = try loadCGImage(from: candidate.imageURL)
                return try lumaBuffer(for: img)
            }
        }

        let lastIndex = candidates.count - 1
        let afterBuffer = buffers[lastIndex]

        // 1. Prefer earliest distinct state vs `t` (captures the full before -> after transition cleanly)
        var bestScoreVsAfter = ImageDiffScore(meanDiff: 0, maxTileDiff: 0, maxTileChangedFraction: 0)
        var earliestChangedIndex: Int?
        var earliestChangedScore: ImageDiffScore?

        for i in 0..<lastIndex {
            let score = computeDiff(lumaA: buffers[i], lumaB: afterBuffer)
            if score.maxTileDiff > bestScoreVsAfter.maxTileDiff || score.meanDiff > bestScoreVsAfter.meanDiff {
                bestScoreVsAfter = score
            }
            if earliestChangedIndex == nil && isVisualChange(score, sensitivity: sensitivity) {
                earliestChangedIndex = i
                earliestChangedScore = score
            }
        }

        if let idx = earliestChangedIndex, let score = earliestChangedScore {
            return FrameComparisonResult(
                hasVisualChange: true,
                diffScore: score,
                beforeFrame: candidates[idx],
                afterFrame: last
            )
        }

        // 2. Fallback: check if a transient UI state (e.g. toast/popup) appeared and disappeared inside the window
        var bestPairScore = bestScoreVsAfter
        var bestPair: (Int, Int)?
        for i in 0..<(candidates.count - 1) {
            for j in (i + 1)..<candidates.count {
                let score = computeDiff(lumaA: buffers[i], lumaB: buffers[j])
                if isVisualChange(score, sensitivity: sensitivity) {
                    if bestPair == nil || score.maxTileDiff > bestPairScore.maxTileDiff {
                        bestPair = (i, j)
                        bestPairScore = score
                    }
                }
            }
        }

        if let (i, j) = bestPair {
            return FrameComparisonResult(
                hasVisualChange: true,
                diffScore: bestPairScore,
                beforeFrame: candidates[i],
                afterFrame: candidates[j]
            )
        }

        return FrameComparisonResult(
            hasVisualChange: false,
            diffScore: bestScoreVsAfter,
            beforeFrame: nil,
            afterFrame: last
        )
    }

    /// Renders a crisp side-by-side comparison PNG with dark header bar labels (`BEFORE · MM:SS (t-6s)` | `AFTER · MM:SS (t)`).
    public static func renderSideBySide(
        beforeImage: CGImage,
        beforeLabel: String,
        afterImage: CGImage,
        afterLabel: String,
        to outputURL: URL,
        maxPanelWidth: Int = 1600
    ) throws -> CGImage {
        try autoreleasepool {
            let baseW = max(beforeImage.width, afterImage.width)
            let baseH = max(beforeImage.height, afterImage.height)

            let scale: Double = baseW > maxPanelWidth ? Double(maxPanelWidth) / Double(baseW) : 1.0
            let panelW = max(1, Int((Double(baseW) * scale).rounded()))
            let panelH = max(1, Int((Double(baseH) * scale).rounded()))
            let dividerW = 4
            let headerH = max(40, min(64, Int((Double(panelH) * 0.06).rounded())))

            let totalW = panelW * 2 + dividerW
            let totalH = panelH + headerH

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: totalW,
                height: totalH,
                bitsPerComponent: 8,
                bytesPerRow: totalW * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw FeedbackError.imageProcessingFailed("Could not allocate CGContext for side-by-side composite")
            }

            ctx.interpolationQuality = .high

            // Background fill (dark slate)
            ctx.setFillColor(CGColor(red: 0.094, green: 0.102, blue: 0.125, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))

            // Draw images (CoreGraphics origin is bottom-left, so header is at y = panelH ... totalH)
            ctx.draw(beforeImage, in: CGRect(x: 0, y: 0, width: panelW, height: panelH))
            ctx.draw(afterImage, in: CGRect(x: panelW + dividerW, y: 0, width: panelW, height: panelH))

            // Vertical divider
            ctx.setFillColor(CGColor(red: 0.22, green: 0.25, blue: 0.32, alpha: 1.0))
            ctx.fill(CGRect(x: panelW, y: 0, width: dividerW, height: totalH))

            // Subtle accent bars along top edge of each header
            let accentH: CGFloat = 3.0
            // Amber accent for BEFORE
            ctx.setFillColor(CGColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: CGFloat(totalH) - accentH, width: CGFloat(panelW), height: accentH))
            // Emerald accent for AFTER
            ctx.setFillColor(CGColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1.0))
            ctx.fill(CGRect(x: CGFloat(panelW + dividerW), y: CGFloat(totalH) - accentH, width: CGFloat(panelW), height: accentH))

            // Draw crisp header labels using CoreText
            let fontSize = max(14.0, min(22.0, Double(headerH) * 0.42))
            drawHeaderText(
                beforeLabel,
                in: ctx,
                x: 16,
                headerBottomY: CGFloat(panelH),
                headerHeight: CGFloat(headerH),
                fontSize: CGFloat(fontSize)
            )
            drawHeaderText(
                afterLabel,
                in: ctx,
                x: CGFloat(panelW + dividerW) + 16,
                headerBottomY: CGFloat(panelH),
                headerHeight: CGFloat(headerH),
                fontSize: CGFloat(fontSize)
            )

            guard let resultImage = ctx.makeImage() else {
                throw FeedbackError.imageProcessingFailed("Failed to create CGImage from side-by-side context")
            }
            try savePNG(resultImage, to: outputURL)
            return resultImage
        }
    }

    private static func drawHeaderText(
        _ text: String,
        in ctx: CGContext,
        x: CGFloat,
        headerBottomY: CGFloat,
        headerHeight: CGFloat,
        fontSize: CGFloat
    ) {
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let textColor = CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: textColor
        ]
        let attrString = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrString)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let baselineY = headerBottomY + (headerHeight - (ascent + descent)) / 2.0 + descent

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
