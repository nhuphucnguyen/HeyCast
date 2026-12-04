// Renders the HeyCast app icon (warm gradient tile + white vector bolt) and
// writes iconset PNGs; `make_app.sh` turns them into an .icns with iconutil.
// Every size is drawn from vectors at its own pixel size, on the macOS icon
// grid: an 824 px body on a 1024 px canvas, ~185 px corner radius.
// Usage: swift scripts/make_icon.swift <output-iconset-dir>
import AppKit

let outDir = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "build/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let canvas: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let cornerRadius: CGFloat = 185

/// Bolt outline in a unit box (y up).
let boltPoints: [CGPoint] = [
    CGPoint(x: 0.64, y: 1.00),
    CGPoint(x: 0.18, y: 0.42),
    CGPoint(x: 0.46, y: 0.42),
    CGPoint(x: 0.36, y: 0.00),
    CGPoint(x: 0.84, y: 0.60),
    CGPoint(x: 0.56, y: 0.60),
]

func boltPath(height: CGFloat, center: CGPoint) -> CGPath {
    let width = height  // unit box is square; the outline spans x 0.18...0.84
    let origin = CGPoint(x: center.x - width * 0.51, y: center.y - height / 2)
    let path = CGMutablePath()
    path.addLines(between: boltPoints.map {
        CGPoint(x: origin.x + $0.x * width, y: origin.y + $0.y * height)
    })
    path.closeSubpath()
    return path
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    let small = pixels <= 32

    // Tile with the grid's drop shadow (dropped at tiny sizes, where it blurs).
    let tile = CGPath(roundedRect: body, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    ctx.saveGState()
    if !small {
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28,
                      color: NSColor(white: 0, alpha: 0.3).cgColor)
    }
    ctx.addPath(tile)
    ctx.setFillColor(NSColor(srgbRed: 0.97, green: 0.55, blue: 0.15, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    let colors = [NSColor(srgbRed: 1.00, green: 0.78, blue: 0.24, alpha: 1).cgColor,
                  NSColor(srgbRed: 0.96, green: 0.45, blue: 0.12, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: body.minX, y: body.maxY),
                           end: CGPoint(x: body.maxX, y: body.minY), options: [])
    ctx.restoreGState()

    // The bolt fills more of the tile at small sizes so it still reads.
    let bolt = boltPath(height: body.height * (small ? 0.74 : 0.6), center: CGPoint(x: body.midX, y: body.midY))
    ctx.saveGState()
    if !small {
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18,
                      color: NSColor(srgbRed: 0.55, green: 0.2, blue: 0, alpha: 0.35).cgColor)
    }
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)  // one shadow for fill + stroke
    ctx.addPath(bolt)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(small ? 0 : 16)
    ctx.setLineJoin(.round)
    ctx.drawPath(using: small ? .fill : .fillStroke)
    ctx.endTransparencyLayer()
    ctx.restoreGState()

    return rep.representation(using: .png, properties: [:])!
}

let sizes: [(String, Int)] = [
    ("16x16", 16), ("16x16@2x", 32),
    ("32x32", 32), ("32x32@2x", 64),
    ("128x128", 128), ("128x128@2x", 256),
    ("256x256", 256), ("256x256@2x", 512),
    ("512x512", 512), ("512x512@2x", 1024),
]
for (name, pixels) in sizes {
    try! render(pixels: pixels).write(to: URL(fileURLWithPath: "\(outDir)/icon_\(name).png"))
}
print("iconset written to \(outDir)")
