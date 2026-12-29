import AppKit
import CoreGraphics
import ScreenCaptureKit

enum ScreenCaptureService {
    static func displayID(containing point: CGPoint) -> CGDirectDisplayID? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main,
              let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }

        return CGDirectDisplayID(displayID.uint32Value)
    }

    static func captureDisplay(displayID: CGDirectDisplayID, showsCursor: Bool) async -> ScreenSnapshot? {
        do {
            let content = try await SCShareableContent.current
            guard let screen = NSScreen.screens.first(where: { screen in
                guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                    return false
                }

                return CGDirectDisplayID(screenNumber.uint32Value) == displayID
            }),
            let display = content.displays.first(where: { $0.displayID == displayID }) else {
                return nil
            }
            let cursor = showsCursor ? cursorSnapshot() : nil
            guard let image = try await capture(display: display, frame: screen.frame, cursor: cursor) else {
                return nil
            }

            return ScreenSnapshot(image: image, frame: screen.frame)
        } catch {
            return nil
        }
    }

    private static func capture(
        display: SCDisplay,
        frame: CGRect,
        cursor: CursorSnapshot?
    ) async throws -> CGImage? {
        let displayBounds = CGDisplayBounds(display.displayID)
        let image: CGImage?

        if #available(macOS 15.2, *) {
            image = try await SCScreenshotManager.captureImage(in: displayBounds)
        } else if #available(macOS 15.0, *) {
            image = try await captureFilteredDisplay(display: display, frame: frame)
        } else {
            image = captureLegacyDesktop(in: displayBounds)
        }

        guard let image else { return nil }
        guard let cursor,
              frame.contains(cursor.location) else {
            return image
        }

        return draw(cursor, on: image, in: frame) ?? image
    }

    @available(macOS 14.0, *)
    private static func captureFilteredDisplay(display: SCDisplay, frame: CGRect) async throws -> CGImage? {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = NSScreen.screens.first { screen in
            guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }

            return display.displayID == CGDirectDisplayID(displayID.uint32Value)
        }?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let configuration = SCStreamConfiguration()
        configuration.width = Int(frame.width * scale)
        configuration.height = Int(frame.height * scale)
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.captureResolution = .best

        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }

                continuation.resume(returning: image)
            }
        }
    }

    @available(macOS, introduced: 13.0, obsoleted: 15.0)
    private static func captureLegacyDesktop(in bounds: CGRect) -> CGImage? {
        CGWindowListCreateImage(
            bounds,
            .optionOnScreenOnly,
            kCGNullWindowID,
            .bestResolution
        )
    }

    private static func cursorSnapshot() -> CursorSnapshot? {
        // The capturing app is usually not the active one, so its own
        // NSCursor.current says nothing about what is on screen.
        let cursor = NSCursor.currentSystem ?? NSCursor.current
        var proposedRect = CGRect(origin: .zero, size: cursor.image.size)
        guard let image = cursor.image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            return nil
        }

        return CursorSnapshot(
            image: image,
            size: cursor.image.size,
            hotSpot: cursor.hotSpot,
            location: NSEvent.mouseLocation
        )
    }

    private static func draw(_ cursor: CursorSnapshot, on image: CGImage, in frame: CGRect) -> CGImage? {
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setBlendMode(.copy)
        context.draw(image, in: bounds)

        let scaleX = CGFloat(image.width) / frame.width
        let scaleY = CGFloat(image.height) / frame.height
        let pointer = CGPoint(
            x: cursor.location.x - frame.minX,
            y: cursor.location.y - frame.minY
        )
        let cursorRect = CGRect(
            x: (pointer.x - cursor.hotSpot.x) * scaleX,
            y: (pointer.y - (cursor.size.height - cursor.hotSpot.y)) * scaleY,
            width: cursor.size.width * scaleX,
            height: cursor.size.height * scaleY
        )

        context.setBlendMode(.normal)
        context.draw(cursor.image, in: cursorRect)
        return context.makeImage()
    }
}

private struct CursorSnapshot {
    let image: CGImage
    let size: CGSize
    let hotSpot: CGPoint
    let location: CGPoint
}

struct ScreenSnapshot {
    let image: CGImage
    let frame: CGRect

    var nsImage: NSImage {
        NSImage(cgImage: image, size: frame.size)
    }
}
