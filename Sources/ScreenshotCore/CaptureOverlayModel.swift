import AppKit
import Combine

@MainActor
final class CaptureOverlayModel: ObservableObject {
    @Published var selection: CGRect?
    @Published var isSelectingArea = false
    @Published var currentTool: CaptureTool = .pen
    @Published var currentColor: NSColor {
        didSet {
            Self.saveCurrentColor(currentColor)
        }
    }
    @Published var currentStrokeWidth: StrokeWidth = .medium
    @Published var annotations: [Annotation] = []
    @Published var draftAnnotation: Annotation?
    @Published var textAnnotationDraft: TextAnnotationDraft?

    let snapshot: ScreenSnapshot
    let visibleFrame: CGRect

    var onCancel: (() -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?

    private var selectionStart: CGPoint?
    private var annotationStart: CGPoint?
    private var redoStack: [Annotation] = []

    private static let currentColorKey = "screenshot.annotationColor"

    init(snapshot: ScreenSnapshot, visibleFrame: CGRect) {
        self.snapshot = snapshot
        self.visibleFrame = visibleFrame
        currentColor = Self.savedCurrentColor ?? Theme.inkNSColor
    }

    var selectionInScreenCoordinates: CGRect? {
        guard let selection else { return nil }
        return localRectToScreen(selection)
    }

    func localPointToScreen(_ point: CGPoint) -> CGPoint {
        CGPoint(x: visibleFrame.minX + point.x, y: visibleFrame.maxY - point.y)
    }

    func localRectToScreen(_ rect: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.minX + rect.minX,
            y: visibleFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    func screenPointToLocal(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - visibleFrame.minX, y: visibleFrame.maxY - point.y)
    }

    func beginSelection(at point: CGPoint) {
        selectionStart = point
        isSelectingArea = true
        selection = CGRect(origin: point, size: .zero)
        annotations = []
        redoStack = []
        draftAnnotation = nil
        textAnnotationDraft = nil
    }

    func updateSelection(to point: CGPoint) {
        guard let selectionStart else { return }
        selection = normalizedRect(from: selectionStart, to: point)
    }

    func endSelection(at point: CGPoint) {
        updateSelection(to: point)
        selectionStart = nil
        isSelectingArea = false
    }

    func beginAnnotation(at point: CGPoint) {
        guard let selection, selection.contains(point) else { return }

        let screenPoint = localPointToScreen(point)
        annotationStart = screenPoint

        if currentTool == .text {
            textAnnotationDraft = TextAnnotationDraft(point: screenPoint, color: currentColor)
            return
        }

        draftAnnotation = Annotation(
            tool: currentTool,
            points: [screenPoint],
            color: effectiveColor,
            lineWidth: effectiveLineWidth,
            text: nil
        )
    }

    func updateAnnotation(to point: CGPoint) {
        guard var draftAnnotation else { return }

        let screenPoint = localPointToScreen(point)
        switch draftAnnotation.tool {
        case .pen, .highlighter:
            draftAnnotation.points.append(screenPoint)
        case .line, .arrow, .rectangle, .ellipse:
            draftAnnotation.points = [annotationStart ?? screenPoint, screenPoint]
        case .text:
            break
        }

        self.draftAnnotation = draftAnnotation
    }

    func endAnnotation(at point: CGPoint) {
        updateAnnotation(to: point)

        if let draftAnnotation {
            annotations.append(draftAnnotation)
            redoStack = []
        }

        draftAnnotation = nil
        annotationStart = nil
    }

    func undo() {
        if textAnnotationDraft != nil {
            textAnnotationDraft = nil
            return
        }

        guard let annotation = annotations.popLast() else { return }
        redoStack.append(annotation)
    }

    func redo() {
        guard let annotation = redoStack.popLast() else { return }
        annotations.append(annotation)
    }

    func commitTextAnnotation() {
        guard let draft = textAnnotationDraft else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !text.isEmpty else {
            textAnnotationDraft = nil
            return
        }

        let editorOrigin = screenPointToLocal(draft.point)
        let textOrigin = localPointToScreen(CGPoint(
            x: editorOrigin.x + TextAnnotationLayout.textInsetX,
            y: editorOrigin.y + TextAnnotationLayout.textInsetY
        ))

        annotations.append(Annotation(
            tool: .text,
            points: [textOrigin],
            color: draft.color,
            lineWidth: 2,
            text: text,
            width: draft.width
        ))
        redoStack = []
        textAnnotationDraft = nil
    }

    func cancelTextAnnotation() {
        textAnnotationDraft = nil
    }

    func setTextDraft(localPoint: CGPoint) {
        guard var draft = textAnnotationDraft,
              let selection else { return }

        let clampedPoint = CGPoint(
            x: min(max(localPoint.x, selection.minX), selection.maxX - 24),
            y: min(max(localPoint.y, selection.minY), selection.maxY - 24)
        )
        draft.point = localPointToScreen(clampedPoint)
        textAnnotationDraft = draft
    }

    func setTextDraft(width: CGFloat) {
        guard var draft = textAnnotationDraft,
              let selection else { return }

        let localPoint = screenPointToLocal(draft.point)
        let maxWidth = max(80, selection.maxX - localPoint.x - 8)
        draft.width = min(max(width, 80), maxWidth)
        textAnnotationDraft = draft
    }

    private var effectiveLineWidth: CGFloat {
        currentTool == .highlighter ? currentStrokeWidth.rawValue * 3 : currentStrokeWidth.rawValue
    }

    private var effectiveColor: NSColor {
        currentTool == .highlighter ? currentColor.withAlphaComponent(0.35) : currentColor
    }

    private static var savedCurrentColor: NSColor? {
        guard let storedComponents = UserDefaults.standard.array(forKey: currentColorKey),
              storedComponents.count == 4 else {
            return nil
        }

        let components = storedComponents.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard components.count == 4,
              components.allSatisfy(\.isFinite) else {
            return nil
        }

        return NSColor(
            srgbRed: components[0],
            green: components[1],
            blue: components[2],
            alpha: components[3]
        )
    }

    private static func saveCurrentColor(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return }

        UserDefaults.standard.set(
            [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent],
            forKey: currentColorKey
        )
    }

    private func normalizedRect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(start.x - end.x),
            height: abs(start.y - end.y)
        )
    }
}
