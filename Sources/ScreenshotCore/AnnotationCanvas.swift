import SwiftUI

struct AnnotationCanvas: View {
    @ObservedObject var model: CaptureOverlayModel

    var body: some View {
        Canvas { context, _ in
            for annotation in model.annotations {
                draw(annotation, in: &context)
            }

            if let draftAnnotation = model.draftAnnotation {
                draw(draftAnnotation, in: &context)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(_ annotation: Annotation, in context: inout GraphicsContext) {
        let points = annotation.points.map(model.screenPointToLocal)
        guard let first = points.first else { return }

        var path = Path()
        let color = Color(nsColor: annotation.color)
        let style = StrokeStyle(lineWidth: annotation.lineWidth, lineCap: .round, lineJoin: .round)

        switch annotation.tool {
        case .pen, .highlighter:
            path.move(to: first)
            points.dropFirst().forEach { path.addLine(to: $0) }
            context.stroke(path, with: .color(color), style: style)
        case .line, .arrow:
            guard let last = points.last else { return }
            path.move(to: first)
            path.addLine(to: last)
            context.stroke(path, with: .color(color), style: style)

            if annotation.tool == .arrow {
                drawArrowHead(from: first, to: last, color: color, width: annotation.lineWidth, context: &context)
            }
        case .rectangle:
            guard let last = points.last else { return }
            path.addRect(CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(first.x - last.x),
                height: abs(first.y - last.y)
            ))
            context.stroke(path, with: .color(color), style: style)
        case .ellipse:
            guard let last = points.last else { return }
            path.addEllipse(in: CGRect(
                x: min(first.x, last.x),
                y: min(first.y, last.y),
                width: abs(first.x - last.x),
                height: abs(first.y - last.y)
            ))
            context.stroke(path, with: .color(color), style: style)
        case .text:
            let text = Text(annotation.text?.isEmpty == false ? annotation.text! : "Text")
                .font(.system(size: 22, weight: .medium))
                .foregroundColor(color)
            context.draw(
                text,
                in: CGRect(
                    x: first.x,
                    y: first.y,
                    width: annotation.width ?? 220,
                    height: 400
                )
            )
        }
    }

    private func drawArrowHead(from start: CGPoint, to end: CGPoint, color: Color, width: CGFloat, context: inout GraphicsContext) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let length: CGFloat = 14 + width
        let spread: CGFloat = .pi / 7
        let left = CGPoint(x: end.x - length * cos(angle - spread), y: end.y - length * sin(angle - spread))
        let right = CGPoint(x: end.x - length * cos(angle + spread), y: end.y - length * sin(angle + spread))

        var path = Path()
        path.move(to: end)
        path.addLine(to: left)
        path.move(to: end)
        path.addLine(to: right)
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}
