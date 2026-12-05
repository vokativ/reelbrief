import AppKit
import Foundation

enum MenuBarIcon {
    /// Custom vector-drawn vintage 35mm Hollywood movie camera silhouette (18x18pt template image).
    /// Automatically adapts to macOS light & dark menu bars.
    @MainActor
    static let cameraTemplate: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setFill()
            NSColor.black.setStroke()

            // 1. Twin film reels on top (drawn with even-odd center hub cutouts)
            let leftReel = NSBezierPath(ovalIn: NSRect(x: 4.0, y: 10.6, width: 5.0, height: 5.0))
            leftReel.append(NSBezierPath(ovalIn: NSRect(x: 5.7, y: 12.3, width: 1.6, height: 1.6)))
            leftReel.windingRule = .evenOdd
            leftReel.fill()

            let rightReel = NSBezierPath(ovalIn: NSRect(x: 9.2, y: 10.6, width: 5.0, height: 5.0))
            rightReel.append(NSBezierPath(ovalIn: NSRect(x: 10.9, y: 12.3, width: 1.6, height: 1.6)))
            rightReel.windingRule = .evenOdd
            rightReel.fill()

            // 2. Boxy vintage camera body
            let body = NSBezierPath(
                roundedRect: NSRect(x: 4.5, y: 4.3, width: 9.2, height: 6.2),
                xRadius: 1.3,
                yRadius: 1.3
            )
            body.fill()

            // 3. Flared matte-box lens hood on the left
            let lens = NSBezierPath()
            lens.move(to: NSPoint(x: 4.6, y: 8.8))
            lens.line(to: NSPoint(x: 1.3, y: 9.9))
            lens.line(to: NSPoint(x: 1.3, y: 4.9))
            lens.line(to: NSPoint(x: 4.6, y: 6.0))
            lens.close()
            lens.fill()

            // 4. Viewfinder eyepiece on the right
            let eyepiece = NSBezierPath(
                roundedRect: NSRect(x: 13.7, y: 6.6, width: 2.5, height: 2.2),
                xRadius: 0.5,
                yRadius: 0.5
            )
            eyepiece.fill()

            // 5. Compact tripod head & legs hint underneath
            let mount = NSBezierPath(
                roundedRect: NSRect(x: 7.4, y: 3.1, width: 3.4, height: 1.3),
                xRadius: 0.4,
                yRadius: 0.4
            )
            mount.fill()

            let legs = NSBezierPath()
            legs.lineWidth = 1.25
            legs.lineCapStyle = .round
            legs.move(to: NSPoint(x: 8.3, y: 3.2))
            legs.line(to: NSPoint(x: 6.2, y: 1.2))
            legs.move(to: NSPoint(x: 9.9, y: 3.2))
            legs.line(to: NSPoint(x: 12.0, y: 1.2))
            legs.move(to: NSPoint(x: 9.1, y: 3.2))
            legs.line(to: NSPoint(x: 9.1, y: 1.1))
            legs.stroke()

            return true
        }
        image.isTemplate = true
        return image
    }()
}
