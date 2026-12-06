import AppKit

/// The HeyCast "cast spark" mark as a monochrome template image for the
/// menu bar. Mirrors assets/icon/menubar-glyph.svg (18×18 pt, y down).
enum BrandGlyph {
    static func menuBarImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.set()

            // cast trail
            let trail = NSBezierPath()
            trail.move(to: NSPoint(x: 2.6, y: 15.6))
            trail.curve(to: NSPoint(x: 8.6, y: 8.4),
                        controlPoint1: NSPoint(x: 4.0, y: 11.6),
                        controlPoint2: NSPoint(x: 6.0, y: 9.6))
            trail.lineWidth = 2.1
            trail.lineCapStyle = .round
            trail.stroke()

            // four-point spark
            star(center: NSPoint(x: 11.6, y: 6.4), radius: 5.6).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "HeyCast"
        return image
    }

    private static func star(center c: NSPoint, radius r: CGFloat) -> NSBezierPath {
        let a = 0.10 * r, b = 0.33 * r, d = 0.25 * r, e = 0.20 * r
        let p = NSBezierPath()
        p.move(to: NSPoint(x: c.x, y: c.y - r))
        p.curve(to: NSPoint(x: c.x + r, y: c.y),
                controlPoint1: NSPoint(x: c.x + a, y: c.y - b), controlPoint2: NSPoint(x: c.x + d, y: c.y - e))
        p.curve(to: NSPoint(x: c.x, y: c.y + r),
                controlPoint1: NSPoint(x: c.x + d, y: c.y + e), controlPoint2: NSPoint(x: c.x + a, y: c.y + b))
        p.curve(to: NSPoint(x: c.x - r, y: c.y),
                controlPoint1: NSPoint(x: c.x - a, y: c.y + b), controlPoint2: NSPoint(x: c.x - d, y: c.y + e))
        p.curve(to: NSPoint(x: c.x, y: c.y - r),
                controlPoint1: NSPoint(x: c.x - d, y: c.y - e), controlPoint2: NSPoint(x: c.x - a, y: c.y - b))
        p.close()
        return p
    }
}
