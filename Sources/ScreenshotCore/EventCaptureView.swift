import AppKit
import SwiftUI

/// Cursors for the controls drawn over the canvas. Where regions overlap, the
/// highest raw value wins, so a button beats the toolbar it sits in.
enum OverlayCursor: Int {
    case arrow, iBeam, pointingHand

    var nsCursor: NSCursor {
        switch self {
        case .arrow: return .arrow
        case .iBeam: return .iBeam
        case .pointingHand: return .pointingHand
        }
    }
}

struct CursorRegion: Equatable {
    let frame: CGRect
    let cursor: OverlayCursor
}

struct EventCaptureView: NSViewRepresentable {
    @ObservedObject var model: CaptureOverlayModel
    let cursorRegions: [CursorRegion]

    func makeNSView(context: Context) -> CaptureEventView {
        let view = CaptureEventView()
        view.model = model
        view.cursorRegions = cursorRegions
        return view
    }

    func updateNSView(_ nsView: CaptureEventView, context: Context) {
        nsView.model = model
        nsView.cursorRegions = cursorRegions
    }
}

final class CaptureEventView: NSView {
    weak var model: CaptureOverlayModel?
    var cursorRegions: [CursorRegion] = []
    private var mode: InteractionMode = .selecting

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    // This view alone sets the overlay's cursor. A crosshair cursor rect would
    // cover the toolbars too, and AppKit would keep restoring it over them.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor(at: convert(event.locationInWindow, from: nil)).set()
    }

    private func cursor(at point: CGPoint) -> NSCursor {
        cursorRegions
            .filter { $0.frame.contains(point) }
            .max { $0.cursor.rawValue < $1.cursor.rawValue }?
            .cursor.nsCursor ?? .crosshair
    }

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)

        if model.selection == nil {
            mode = .selecting
            model.beginSelection(at: point)
        } else {
            mode = .annotating
            model.beginAnnotation(at: point)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch mode {
        case .selecting:
            model.updateSelection(to: point)
        case .annotating:
            model.updateAnnotation(to: point)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch mode {
        case .selecting:
            model.endSelection(at: point)
        case .annotating:
            model.endAnnotation(at: point)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 6, modifiers.contains(.command) {
            if modifiers.contains(.shift) {
                model.redo()
            } else {
                model.undo()
            }
            return
        }

        switch event.keyCode {
        case 36:
            model.onCopy?()
        case 51:
            model.undo()
        case 53:
            model.onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    private enum InteractionMode {
        case selecting
        case annotating
    }
}
