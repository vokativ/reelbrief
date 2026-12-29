import CoreGraphics
import Foundation

public struct ImageDiffScore: Codable, Sendable, Equatable {
    public let meanDiff: Double
    public let maxTileDiff: Double
    public let maxTileChangedFraction: Double

    public init(meanDiff: Double, maxTileDiff: Double, maxTileChangedFraction: Double) {
        self.meanDiff = meanDiff
        self.maxTileDiff = maxTileDiff
        self.maxTileChangedFraction = maxTileChangedFraction
    }

    public static let zero = ImageDiffScore(meanDiff: 0, maxTileDiff: 0, maxTileChangedFraction: 0)
}

/// Compares small grayscale thumbnails of the screen.
public enum ImageDiff {
    static let gridCols = 8
    static let gridRows = 6
    /// Per-pixel luma change (out of 255) that counts as "changed" (~7%).
    static let perPixelDeltaThreshold = 18

    /// Downsamples an image to `width` x `height` 8-bit grayscale.
    public static func lumaBuffer(
        for image: CGImage,
        width: Int = LumaFrame.defaultWidth,
        height: Int = LumaFrame.defaultHeight
    ) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else {
            throw FeedbackError.imageProcessingFailed("Could not create grayscale CGContext")
        }
        return buffer
    }

    public static func lumaFrame(for image: CGImage, timeSec: Double = 0) throws -> LumaFrame {
        LumaFrame(
            timeSec: timeSec,
            width: LumaFrame.defaultWidth,
            height: LumaFrame.defaultHeight,
            pixels: try lumaBuffer(for: image)
        )
    }

    public static func computeDiff(_ a: LumaFrame, _ b: LumaFrame) -> ImageDiffScore {
        precondition(a.width == b.width && a.height == b.height)
        let count = a.width * a.height
        let hasChroma: Bool
        if let ca = a.chroma, let cb = b.chroma, ca.count == count, cb.count == count {
            hasChroma = true
        } else {
            hasChroma = false
        }
        return a.pixels.withUnsafeBufferPointer { la in
            b.pixels.withUnsafeBufferPointer { lb in
                if hasChroma, let ca = a.chroma, let cb = b.chroma {
                    return ca.withUnsafeBufferPointer { caPtr in
                        cb.withUnsafeBufferPointer { cbPtr in
                            computeDiffCore(
                                la: la, lb: lb,
                                ca: caPtr, cb: cbPtr,
                                width: a.width, height: a.height
                            )
                        }
                    }
                }
                return computeDiffCore(la: la, lb: lb, ca: nil, cb: nil, width: a.width, height: a.height)
            }
        }
    }

    public static func computeDiff(lumaA: [UInt8], lumaB: [UInt8], width: Int, height: Int) -> ImageDiffScore {
        precondition(lumaA.count == width * height && lumaB.count == width * height)
        return lumaA.withUnsafeBufferPointer { la in
            lumaB.withUnsafeBufferPointer { lb in
                computeDiffCore(la: la, lb: lb, ca: nil, cb: nil, width: width, height: height)
            }
        }
    }

    @inline(__always)
    private static func pixelDelta(
        la: UnsafeBufferPointer<UInt8>,
        lb: UnsafeBufferPointer<UInt8>,
        ca: UnsafeBufferPointer<UInt8>?,
        cb: UnsafeBufferPointer<UInt8>?,
        index i: Int
    ) -> Int {
        let dl = abs(Int(la[i]) - Int(lb[i]))
        if let ca, let cb {
            // Color differences count double: chroma values are on a smaller scale than brightness,
            // and people notice color changes in a UI (pale banners, highlighted buttons) strongly.
            let dc = min(255, 2 * abs(Int(ca[i]) - Int(cb[i])))
            return dl >= dc ? dl : dc
        }
        return dl
    }

    private static func computeDiffCore(
        la: UnsafeBufferPointer<UInt8>,
        lb: UnsafeBufferPointer<UInt8>,
        ca: UnsafeBufferPointer<UInt8>?,
        cb: UnsafeBufferPointer<UInt8>?,
        width: Int,
        height: Int
    ) -> ImageDiffScore {
        let count = width * height
        guard count > 0 else { return .zero }

        var totalAbsDiff = 0
        for i in 0..<count {
            totalAbsDiff += pixelDelta(la: la, lb: lb, ca: ca, cb: cb, index: i)
        }
        let meanDiff = Double(totalAbsDiff) / (Double(count) * 255.0)

        let tileW = max(1, width / gridCols)
        let tileH = max(1, height / gridRows)
        let tilePixels = tileW * tileH

        var bestTileDiff = 0.0
        var bestTileChangedFraction = 0.0

        for row in 0..<gridRows {
            let yStart = row * tileH
            let yEnd = min(height, yStart + tileH)
            for col in 0..<gridCols {
                let xStart = col * tileW
                let xEnd = min(width, xStart + tileW)
                var tileDiffSum = 0
                var changedPixels = 0
                for y in yStart..<yEnd {
                    let rowOffset = y * width
                    for x in xStart..<xEnd {
                        let d = pixelDelta(la: la, lb: lb, ca: ca, cb: cb, index: rowOffset + x)
                        tileDiffSum += d
                        if d > perPixelDeltaThreshold {
                            changedPixels += 1
                        }
                    }
                }
                let tileMean = Double(tileDiffSum) / (Double(tilePixels) * 255.0)
                if tileMean > bestTileDiff {
                    bestTileDiff = tileMean
                    bestTileChangedFraction = Double(changedPixels) / Double(tilePixels)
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
        return score.maxTileDiff >= sensitivity.maxTileDiffThreshold
            && score.maxTileChangedFraction >= sensitivity.minChangedTileFraction
    }

    /// The bounding box of the area that changed between two frames. Uses a 16x9 grid so a moving cursor
    /// or a single changed pixel does not count, then tightens the box to the changed pixels inside those tiles.
    /// Nil when nothing meaningful changed.
    public static func changedRegion(
        _ a: LumaFrame,
        _ b: LumaFrame,
        cols: Int = 16,
        rows: Int = 9,
        minChangedFraction: Double = 0.12
    ) -> NormalizedRect? {
        let width = a.width
        let height = a.height
        let count = width * height
        let hasChroma: Bool
        if let ca = a.chroma, let cb = b.chroma, ca.count == count, cb.count == count {
            hasChroma = true
        } else {
            hasChroma = false
        }

        return a.pixels.withUnsafeBufferPointer { la in
            b.pixels.withUnsafeBufferPointer { lb in
                if hasChroma, let ca = a.chroma, let cb = b.chroma {
                    return ca.withUnsafeBufferPointer { caPtr in
                        cb.withUnsafeBufferPointer { cbPtr in
                            changedRegionCore(
                                la: la, lb: lb, ca: caPtr, cb: cbPtr,
                                width: width, height: height,
                                cols: cols, rows: rows, minChangedFraction: minChangedFraction
                            )
                        }
                    }
                }
                return changedRegionCore(
                    la: la, lb: lb, ca: nil, cb: nil,
                    width: width, height: height,
                    cols: cols, rows: rows, minChangedFraction: minChangedFraction
                )
            }
        }
    }

    private static func changedRegionCore(
        la: UnsafeBufferPointer<UInt8>,
        lb: UnsafeBufferPointer<UInt8>,
        ca: UnsafeBufferPointer<UInt8>?,
        cb: UnsafeBufferPointer<UInt8>?,
        width: Int,
        height: Int,
        cols: Int,
        rows: Int,
        minChangedFraction: Double
    ) -> NormalizedRect? {
        let tileW = max(1, width / cols)
        let tileH = max(1, height / rows)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1

        for row in 0..<rows {
            let ys = (row * tileH)..<(row == rows - 1 ? height : min(height, (row + 1) * tileH))
            for col in 0..<cols {
                let xs = (col * tileW)..<(col == cols - 1 ? width : min(width, (col + 1) * tileW))
                var changed = 0
                var tMinX = Int.max, tMinY = Int.max, tMaxX = -1, tMaxY = -1
                for y in ys {
                    let rowOffset = y * width
                    for x in xs where pixelDelta(la: la, lb: lb, ca: ca, cb: cb, index: rowOffset + x) > perPixelDeltaThreshold {
                        changed += 1
                        tMinX = min(tMinX, x); tMaxX = max(tMaxX, x)
                        tMinY = min(tMinY, y); tMaxY = max(tMaxY, y)
                    }
                }
                let total = ys.count * xs.count
                if total > 0, Double(changed) / Double(total) >= minChangedFraction {
                    minX = min(minX, tMinX); maxX = max(maxX, tMaxX)
                    minY = min(minY, tMinY); maxY = max(maxY, tMaxY)
                }
            }
        }
        guard maxX >= 0 else { return nil }
        // One thumbnail pixel of slack on each side
        let x0 = max(0, minX - 1), y0 = max(0, minY - 1)
        let x1 = min(width, maxX + 2), y1 = min(height, maxY + 2)
        return NormalizedRect(
            x: Double(x0) / Double(width),
            y: Double(y0) / Double(height),
            width: Double(x1 - x0) / Double(width),
            height: Double(y1 - y0) / Double(height)
        )
    }

    /// The part of the frame that ever shows something (not pure black), across all frames.
    /// When recording a single app, everything outside its windows is black: this finds the app's area.
    public static func contentBounds(of frames: [LumaFrame], blackThreshold: UInt8 = 6) -> NormalizedRect {
        guard let first = frames.first else { return .full }
        let width = first.width
        let height = first.height
        var minX = width, minY = height, maxX = -1, maxY = -1

        // Sample every few frames: plenty to find window bounds
        let step = max(1, frames.count / 60)
        for frame in stride(from: 0, to: frames.count, by: step).map({ frames[$0] }) {
            for y in 0..<height {
                let row = y * width
                for x in 0..<width where frame.pixels[row + x] > blackThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return .full }

        // Pad by one thumbnail pixel on each side, then clamp
        let x0 = max(0, minX - 1)
        let y0 = max(0, minY - 1)
        let x1 = min(width, maxX + 2)
        let y1 = min(height, maxY + 2)
        let rect = NormalizedRect(
            x: Double(x0) / Double(width),
            y: Double(y0) / Double(height),
            width: Double(x1 - x0) / Double(width),
            height: Double(y1 - y0) / Double(height)
        )
        // Nearly the whole screen: just use the whole screen
        return rect.area > 0.92 ? .full : rect
    }
}
