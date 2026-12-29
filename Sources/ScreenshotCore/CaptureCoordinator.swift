import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CaptureCoordinator {
    var onFinish: (() -> Void)?

    private let snapshots: [ScreenSnapshot]
    private var windows: [CaptureWindow] = []
    private var models: [CaptureOverlayModel] = []
    /// Frontmost before the save panel activated us; focus returns to it.
    private var appToReactivate: NSRunningApplication?

    init(snapshots: [ScreenSnapshot]) {
        self.snapshots = snapshots
    }

    func begin() {
        for snapshot in snapshots {
            let model = CaptureOverlayModel(snapshot: snapshot, visibleFrame: snapshot.frame)
            model.onCancel = { [weak self] in
                self?.finish()
            }
            model.onCopy = { [weak self, weak model] in
                guard let self, let model else { return }
                self.copySelection(from: model)
            }
            model.onSave = { [weak self, weak model] in
                guard let self, let model else { return }
                self.saveSelection(from: model)
            }

            let view = CaptureOverlayView(model: model)
            let hostingView = NSHostingView(rootView: view)
            hostingView.frame = NSRect(origin: .zero, size: snapshot.frame.size)

            let window = CaptureWindow(
                contentRect: NSRect(origin: .zero, size: snapshot.frame.size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false,
                screen: NSScreen.screens.first { $0.frame == snapshot.frame }
            )
            window.onCopyCommand = { [weak self, weak model] in
                guard let self, let model else { return }
                self.copySelection(from: model)
            }
            window.onUndoCommand = { [weak model] in
                model?.undo()
            }
            window.onRedoCommand = { [weak model] in
                model?.redo()
            }
            window.contentView = hostingView
            // The toolbars are light paper surfaces with dark glyphs, whatever
            // theme the app uses.
            window.appearance = NSAppearance(named: .aqua)
            window.level = .screenSaver
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.orderFrontRegardless()
            window.makeKey()

            windows.append(window)
            models.append(model)
        }

        setSelectionCursor()
    }

    private func setSelectionCursor() {
        NSCursor.crosshair.set()

        // SwiftUI and AppKit finish installing cursor rectangles after the panel
        // is ordered in. Set the cursor again on the next run-loop pass so a
        // stationary pointer changes immediately when capture starts.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.windows.isEmpty else { return }
            NSCursor.crosshair.set()
        }
    }

    private func copySelection(from model: CaptureOverlayModel) {
        guard let image = renderedSelection(from: model),
              let tiff = image.tiffRepresentation,
              let png = Self.pngData(tiff: tiff) else {
            NSSound.beep()
            return
        }

        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(tiff, forType: .tiff)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        finish()
    }

    private func saveSelection(from model: CaptureOverlayModel) {
        guard let image = renderedSelection(from: model),
              let data = image.tiffRepresentation.flatMap(Self.pngData) else {
            NSSound.beep()
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Screenshot-\(Self.timestamp()).png"
        panel.canCreateDirectories = true

        // The overlay normally covers everything, including modal panels.
        windows.forEach { $0.level = .floating }
        if appToReactivate == nil {
            appToReactivate = NSWorkspace.shared.frontmostApplication
        }
        NSApp.activate(ignoringOtherApps: true)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                finish()
                return
            } catch {
                NSAlert(error: error).runModal()
            }
        }

        // Cancelled or failed: back to the markup, nothing is lost.
        windows.forEach { $0.level = .screenSaver }
        windows.first?.makeKeyAndOrderFront(nil)
    }

    private static func pngData(tiff: Data) -> Data? {
        NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    private func renderedSelection(from model: CaptureOverlayModel) -> NSImage? {
        guard let selection = model.selectionInScreenCoordinates,
              selection.width >= 2,
              selection.height >= 2 else {
            return nil
        }

        let screenshot = model.snapshot
        let scale = CGFloat(screenshot.image.width) / screenshot.frame.width
        let cropRect = CGRect(
            x: (selection.minX - screenshot.frame.minX) * scale,
            y: (screenshot.frame.maxY - selection.maxY) * scale,
            width: selection.width * scale,
            height: selection.height * scale
        ).integral

        guard let cropped = screenshot.image.cropping(to: cropRect) else {
            return nil
        }

        let image = NSImage(cgImage: cropped, size: selection.size)
        image.lockFocusFlipped(true)

        NSGraphicsContext.current?.imageInterpolation = .high
        for annotation in model.annotations {
            draw(annotation, in: selection)
        }

        image.unlockFocus()
        return image
    }

    private func draw(_ annotation: Annotation, in selection: CGRect) {
        let translated = annotation.points.map { CGPoint(x: $0.x - selection.minX, y: selection.maxY - $0.y) }
        guard let first = translated.first else { return }

        annotation.color.setStroke()
        annotation.color.setFill()

        switch annotation.tool {
        case .pen, .highlighter:
            let path = NSBezierPath()
            path.lineWidth = annotation.lineWidth
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: first)
            translated.dropFirst().forEach { path.line(to: $0) }
            path.stroke()
        case .line, .arrow:
            guard let last = translated.last else { return }
            let path = NSBezierPath()
            path.lineWidth = annotation.lineWidth
            path.move(to: first)
            path.line(to: last)
            path.stroke()

            if annotation.tool == .arrow {
                drawArrowHead(from: first, to: last, width: annotation.lineWidth)
            }
        case .rectangle:
            guard let last = translated.last else { return }
            let rect = CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(first.x - last.x),
                height: abs(first.y - last.y)
            )
            let path = NSBezierPath(rect: rect)
            path.lineWidth = annotation.lineWidth
            path.stroke()
        case .ellipse:
            guard let last = translated.last else { return }
            let rect = CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(first.x - last.x),
                height: abs(first.y - last.y)
            )
            let path = NSBezierPath(ovalIn: rect)
            path.lineWidth = annotation.lineWidth
            path.stroke()
        case .text:
            let text = annotation.text?.isEmpty == false ? annotation.text! : "Text"
            let attributes: [NSAttributedString.Key: Any] = [
                .foregroundColor: annotation.color,
                .font: NSFont.systemFont(ofSize: 22, weight: .medium)
            ]
            text.draw(
                with: CGRect(x: first.x, y: first.y, width: annotation.width ?? 220, height: 600),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes
            )
        }
    }

    private func drawArrowHead(from start: CGPoint, to end: CGPoint, width: CGFloat) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let length: CGFloat = 14 + width
        let spread: CGFloat = .pi / 7

        let path = NSBezierPath()
        path.lineWidth = width
        path.move(to: end)
        path.line(to: CGPoint(x: end.x - length * cos(angle - spread), y: end.y - length * sin(angle - spread)))
        path.move(to: end)
        path.line(to: CGPoint(x: end.x - length * cos(angle + spread), y: end.y - length * sin(angle + spread)))
        path.stroke()
    }

    private func finish() {
        if NSColorPanel.sharedColorPanelExists {
            // Opened above the overlay; don't leave it floating over other apps.
            NSColorPanel.shared.close()
            NSColorPanel.shared.level = .floating
        }
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        models.removeAll()
        NSCursor.arrow.set()
        appToReactivate?.activate()
        onFinish?()
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}

final class CaptureWindow: NSPanel {
    var onCopyCommand: (() -> Void)?
    var onUndoCommand: (() -> Void)?
    var onRedoCommand: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isCommandZ {
            if event.isShiftCommandZ {
                onRedoCommand?()
            } else {
                onUndoCommand?()
            }
            return true
        }

        if event.isCommandC {
            onCopyCommand?()
            return true
        }

        return super.performKeyEquivalent(with: event)
    }
}

private extension NSEvent {
    var isCommandZ: Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
            && charactersIgnoringModifiers?.lowercased() == "z"
    }

    var isShiftCommandZ: Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)
    }

    var isCommandC: Bool {
        modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
            && charactersIgnoringModifiers?.lowercased() == "c"
    }
}
