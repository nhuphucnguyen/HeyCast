import AppKit
import SwiftUI

struct EventCaptureView: NSViewRepresentable {
    @ObservedObject var model: CaptureOverlayModel

    func makeNSView(context: Context) -> CaptureEventView {
        let view = CaptureEventView()
        view.model = model
        return view
    }

    func updateNSView(_ nsView: CaptureEventView, context: Context) {
        nsView.model = model
    }
}

final class CaptureEventView: NSView {
    weak var model: CaptureOverlayModel?
    private var mode: InteractionMode = .selecting

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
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
