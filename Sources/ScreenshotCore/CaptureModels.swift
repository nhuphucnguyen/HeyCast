import AppKit

enum StrokeWidth: CGFloat, CaseIterable, Identifiable {
    case thin = 2
    case medium = 4
    case thick = 7

    var id: CGFloat { rawValue }
}

enum CaptureTool: String, CaseIterable, Identifiable {
    case pen
    case line
    case arrow
    case rectangle
    case ellipse
    case highlighter
    case text

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .pen: "pencil.tip"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .highlighter: "highlighter"
        case .text: "textformat"
        }
    }
}

struct Annotation: Identifiable {
    let id = UUID()
    var tool: CaptureTool
    var points: [CGPoint]
    var color: NSColor
    var lineWidth: CGFloat
    var text: String?
    var width: CGFloat? = nil
}

struct TextAnnotationDraft: Identifiable {
    let id = UUID()
    var point: CGPoint
    var color: NSColor
    var text = ""
    var width: CGFloat = 220
}

enum TextAnnotationLayout {
    static let textInsetX: CGFloat = 7
    static let textInsetY: CGFloat = 35
}
