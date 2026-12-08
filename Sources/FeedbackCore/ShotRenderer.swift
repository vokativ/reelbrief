import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns planned shots into readable images for people and AI assistants:
/// - zooms into the area that changed when it is small (plus a full-screen "context" image with it outlined),
/// - keeps BEFORE and AFTER as separate images (each stays sharp, instead of two half-size halves),
/// - draws a red ring where the reviewer clicked,
/// - downsizes full screens to at most 1920 px so text stays readable after AI image resizing.
public enum ShotRenderer {
    public static let maxFullLongEdge = 1920
    public static let maxCropLongEdge = 1600
    /// Changes smaller than this share of the visible area get a zoomed crop.
    public static let zoomAreaThreshold = 0.35

    static let red = CGColor(red: 0.93, green: 0.16, blue: 0.20, alpha: 1.0)
    static let headerBackground = CGColor(red: 0.094, green: 0.102, blue: 0.125, alpha: 1.0)
    static let headerText = CGColor(red: 0.96, green: 0.97, blue: 0.98, alpha: 1.0)
    static let beforeAccent = CGColor(red: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
    static let afterAccent = CGColor(red: 0.06, green: 0.73, blue: 0.51, alpha: 1.0)
    static let neutralAccent = CGColor(red: 0.40, green: 0.55, blue: 0.95, alpha: 1.0)

    /// Pixel geometry for one recording.
    public struct Geometry: Sendable {
        /// Visible content area (whole screen, or just the recorded app's windows).
        public let content: NormalizedRect
        /// Size of the video frames the click coordinates refer to.
        public let clickSpaceSize: CGSize?

        public init(content: NormalizedRect, clickSpaceSize: CGSize?) {
            self.content = content
            self.clickSpaceSize = clickSpaceSize
        }
    }

    // MARK: - Public

    public static func render(
        plan: PlannedShot,
        fileStem: String,
        frames: [Double: CGImage],
        geometry: Geometry,
        outputDirectory: URL,
        relativeDirectory: String = "screenshots"
    ) throws -> FeedbackShot {
        guard let afterImage = frames[plan.timeSec] else {
            throw FeedbackError.imageProcessingFailed("Missing frame at \(plan.timeSec)s")
        }
        let W = Double(afterImage.width)
        let H = Double(afterImage.height)
        let content = pixelRect(geometry.content, W, H)
        let clickPoint = plan.click.flatMap { clickPixel($0, geometry: geometry, frameW: W, frameH: H) }

        func path(_ name: String) -> (URL, String) {
            (outputDirectory.appendingPathComponent(name), "\(relativeDirectory)/\(name)")
        }

        switch plan.kind {
        case .still:
            let (url, rel) = path("\(fileStem).png")
            try draw(
                image: afterImage,
                crop: content,
                maxLongEdge: maxFullLongEdge,
                label: label(for: plan, part: .still),
                accent: plan.reason == .flag ? red : neutralAccent,
                box: nil,
                ring: clickPoint,
                to: url
            )
            return FeedbackShot(
                kind: .still,
                reason: plan.reason,
                timeSec: plan.timeSec,
                imagePath: rel,
                click: plan.click
            )

        case .change, .transient:
            guard let beforeTime = plan.beforeTimeSec, let beforeImage = frames[beforeTime] else {
                throw FeedbackError.imageProcessingFailed("Missing BEFORE frame for shot at \(plan.timeSec)s")
            }
            let region = pixelRect(plan.region ?? .full, W, H).intersection(content)
            let regionShare = content.isEmpty || region.isNull ? 1.0 : (region.width * region.height) / (content.width * content.height)
            let zoom = regionShare < zoomAreaThreshold && !region.isNull

            let (beforeURL, beforeRel) = path("\(fileStem)-before.png")
            let (afterURL, afterRel) = path("\(fileStem)-after.png")
            var contextRel: String?

            if zoom {
                let crop = zoomCrop(around: region, within: content)
                try draw(image: beforeImage, crop: crop, maxLongEdge: maxCropLongEdge,
                         label: label(for: plan, part: .before, zoomed: true), accent: beforeAccent,
                         box: nil, ring: clickPoint.flatMap { crop.contains($0) ? $0 : nil }, to: beforeURL)
                try draw(image: afterImage, crop: crop, maxLongEdge: maxCropLongEdge,
                         label: label(for: plan, part: .after, zoomed: true), accent: afterAccent,
                         box: region, ring: nil, to: afterURL)
                let (contextURL, rel) = path("\(fileStem)-context.png")
                try draw(image: afterImage, crop: content, maxLongEdge: maxFullLongEdge,
                         label: label(for: plan, part: .context), accent: neutralAccent,
                         box: region, ring: clickPoint, to: contextURL)
                contextRel = rel
            } else {
                let outline = regionShare < 0.8 ? region : nil
                try draw(image: beforeImage, crop: content, maxLongEdge: maxFullLongEdge,
                         label: label(for: plan, part: .before), accent: beforeAccent,
                         box: nil, ring: clickPoint, to: beforeURL)
                try draw(image: afterImage, crop: content, maxLongEdge: maxFullLongEdge,
                         label: label(for: plan, part: .after), accent: afterAccent,
                         box: outline, ring: nil, to: afterURL)
            }

            return FeedbackShot(
                kind: plan.kind,
                reason: plan.reason,
                timeSec: plan.timeSec,
                beforeTimeSec: beforeTime,
                imagePath: afterRel,
                beforeImagePath: beforeRel,
                contextImagePath: contextRel,
                isZoomedCrop: zoom,
                changedRegion: plan.region,
                click: plan.click,
                diffScore: plan.score?.meanDiff
            )
        }
    }

    // MARK: - Geometry helpers (top-left origin, pixels)

    static func pixelRect(_ r: NormalizedRect, _ W: Double, _ H: Double) -> CGRect {
        CGRect(x: r.x * W, y: r.y * H, width: r.width * W, height: r.height * H).integral
            .intersection(CGRect(x: 0, y: 0, width: W, height: H))
    }

    static func clickPixel(_ click: SessionEvent, geometry: Geometry, frameW: Double, frameH: Double) -> CGPoint? {
        guard let x = click.x, let y = click.y else { return nil }
        var sx = 1.0, sy = 1.0
        if let space = geometry.clickSpaceSize, space.width > 0, space.height > 0 {
            sx = frameW / space.width
            sy = frameH / space.height
        }
        return CGPoint(x: x * sx, y: y * sy)
    }

    /// A crop around `region`, padded, at least 40% x 35% of the content, kept inside the content.
    static func zoomCrop(around region: CGRect, within content: CGRect) -> CGRect {
        let padX = content.width * 0.06
        let padY = content.height * 0.06
        var w = max(region.width + padX * 2, content.width * 0.40)
        var h = max(region.height + padY * 2, content.height * 0.35)
        w = min(w, content.width)
        h = min(h, content.height)
        var x = region.midX - w / 2
        var y = region.midY - h / 2
        x = min(max(x, content.minX), content.maxX - w)
        y = min(max(y, content.minY), content.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h).integral
    }

    // MARK: - Labels

    enum Part { case still, before, after, context }

    static func label(for plan: PlannedShot, part: Part, zoomed: Bool = false) -> String {
        let after = TimestampFormatter.formatMMSS(plan.timeSec)
        let before = TimestampFormatter.formatMMSS(plan.beforeTimeSec ?? plan.timeSec)
        let zoomSuffix = zoomed ? " (zoomed)" : ""
        switch part {
        case .still:
            return plan.reason == .flag ? "FLAGGED · \(after)" : "SCREEN · \(after)"
        case .before:
            return "BEFORE · \(before)\(zoomSuffix)"
        case .after:
            return (plan.kind == .transient ? "BRIEFLY SHOWN · \(after)" : "AFTER · \(after)") + zoomSuffix
        case .context:
            return "WHOLE SCREEN · \(after) (changed area outlined)"
        }
    }

    // MARK: - Drawing

    /// Crops `image` (top-left pixel rect), scales it to fit `maxLongEdge`, adds a label bar, an optional red box
    /// (around `box`, in source pixels) and an optional click ring (at `ring`, in source pixels), and saves a PNG.
    static func draw(
        image: CGImage,
        crop: CGRect,
        maxLongEdge: Int,
        label: String,
        accent: CGColor,
        box: CGRect?,
        ring: CGPoint?,
        to url: URL
    ) throws {
        try autoreleasepool {
            let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
            let cropRect = crop.isNull || crop.isEmpty ? full : crop.intersection(full)
            guard let cropped = image.cropping(to: cropRect) else {
                throw FeedbackError.imageProcessingFailed("Could not crop image")
            }

            let longEdge = Double(max(cropped.width, cropped.height))
            let scale = longEdge > Double(maxLongEdge) ? Double(maxLongEdge) / longEdge : 1.0
            let outW = max(1, Int((Double(cropped.width) * scale).rounded()))
            let imgH = max(1, Int((Double(cropped.height) * scale).rounded()))
            let headerH = max(34, min(52, Int(Double(max(outW, imgH)) * 0.022)))
            let outH = imgH + headerH

            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                throw FeedbackError.imageProcessingFailed("Could not allocate image context")
            }
            ctx.interpolationQuality = .high

            // Header bar (top) with accent line
            ctx.setFillColor(headerBackground)
            ctx.fill(CGRect(x: 0, y: imgH, width: outW, height: headerH))
            ctx.setFillColor(accent)
            ctx.fill(CGRect(x: 0, y: CGFloat(outH) - 3, width: CGFloat(outW), height: 3))
            drawText(label, in: ctx, x: 14, bottomY: CGFloat(imgH), height: CGFloat(headerH))

            // Screenshot
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: imgH))

            // Convert source pixel coords (top-left) into context coords (bottom-left)
            func toCtx(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - cropRect.minX) * scale, y: CGFloat(imgH) - (p.y - cropRect.minY) * scale)
            }

            let lineWidth = max(3.0, Double(max(outW, imgH)) / 480.0)
            if let box, !box.isNull, !box.isEmpty {
                let pad = lineWidth * 2
                let p0 = toCtx(CGPoint(x: box.minX, y: box.minY))
                let p1 = toCtx(CGPoint(x: box.maxX, y: box.maxY))
                let rect = CGRect(x: min(p0.x, p1.x) - pad, y: min(p0.y, p1.y) - pad,
                                  width: abs(p1.x - p0.x) + pad * 2, height: abs(p1.y - p0.y) + pad * 2)
                    .intersection(CGRect(x: 0, y: 0, width: outW, height: imgH).insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
                if !rect.isNull {
                    ctx.setStrokeColor(red)
                    ctx.setLineWidth(lineWidth)
                    ctx.stroke(rect)
                }
            }
            if let ring {
                let c = toCtx(ring)
                let radius = max(20.0, Double(max(outW, imgH)) / 45.0)
                ctx.setStrokeColor(red)
                ctx.setLineWidth(lineWidth)
                ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
                ctx.setFillColor(red)
                let dot = lineWidth * 1.3
                ctx.fillEllipse(in: CGRect(x: c.x - dot, y: c.y - dot, width: dot * 2, height: dot * 2))
            }

            guard let output = ctx.makeImage() else {
                throw FeedbackError.imageProcessingFailed("Could not render image")
            }
            try savePNG(output, to: url)
        }
    }

    public static func savePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw FeedbackError.imageProcessingFailed("Could not create PNG at \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw FeedbackError.imageProcessingFailed("Failed to write PNG at \(url.path)")
        }
    }

    public static func loadCGImage(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw FeedbackError.imageProcessingFailed("Could not decode image at \(url.path)")
        }
        return image
    }

    static func drawText(_ text: String, in ctx: CGContext, x: CGFloat, bottomY: CGFloat, height: CGFloat) {
        let fontSize = max(13.0, min(22.0, height * 0.46))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: headerText
        ]
        guard let attr = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        let baseline = bottomY + (height - (ascent + descent)) / 2.0 + descent
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
