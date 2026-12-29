import AppKit
import SwiftUI

struct CaptureOverlayView: View {
    @ObservedObject var model: CaptureOverlayModel
    @State private var cursorRegions: [CursorRegion] = []

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                DesktopImage(snapshot: model.snapshot, visibleFrame: model.visibleFrame)
                    .frame(width: geometry.size.width, height: geometry.size.height)

                EventCaptureView(model: model, cursorRegions: cursorRegions)

                if let selection = model.selection {
                    DesktopSelectionShape(selection: selection)
                        .fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
                        .allowsHitTesting(false)
                    AnnotationCanvas(model: model)
                        .clipShape(Path(selection))
                        .allowsHitTesting(false)
                    if !model.isSelectingArea, let textAnnotationDraft = model.textAnnotationDraft {
                        TextAnnotationEditor(model: model, draft: textAnnotationDraft)
                    }
                    selectionChrome(selection)
                        .allowsHitTesting(false)
                    if !model.isSelectingArea {
                        toolbars(selection: selection, canvasSize: geometry.size)
                    }
                } else {
                    dimmingLayer
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: "captureOverlay")
            .onPreferenceChange(CursorRegionsKey.self) { cursorRegions = $0 }
            .ignoresSafeArea()
        }
    }

    private var dimmingLayer: some View {
        Color.black.opacity(0.48)
            .allowsHitTesting(false)
    }

    private func selectionChrome(_ selection: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .path(in: selection)
                .stroke(Theme.inkOnInk.opacity(0.92), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))

            ForEach(SelectionCorner.allCases, id: \.self) { corner in
                CornerBracket(selection: selection, corner: corner)
                    .stroke(Theme.inkOnInk, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }

            Text("\(Int(selection.width))x\(Int(selection.height))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.inkOnInk)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                .position(x: selection.minX + 44, y: max(selection.minY - 14, 14))
        }
    }

    @ViewBuilder
    private func toolbars(selection: CGRect, canvasSize: CGSize) -> some View {
        if selection.width > 12, selection.height > 12 {
            let positions = toolbarPositions(selection: selection, canvasSize: canvasSize)

            FloatingToolColumn(model: model)
                .position(positions.column)

            FloatingActionBar(model: model)
                .position(positions.actionBar)
        }
    }

    private func toolbarPositions(selection: CGRect, canvasSize: CGSize) -> (column: CGPoint, actionBar: CGPoint) {
        let toolbarWidth: CGFloat = 46
        let actionBarWidth: CGFloat = 240
        let actionBarHeight: CGFloat = 46
        let toolbarGap: CGFloat = 12
        let selectionGap: CGFloat = 10
        let canvasInset: CGFloat = 6

        let rightX = selection.maxX + toolbarGap + toolbarWidth / 2
        let leftX = selection.minX - toolbarGap - toolbarWidth / 2
        let maximumColumnX = canvasSize.width - canvasInset - toolbarWidth / 2
        let minimumColumnX = canvasInset + toolbarWidth / 2
        var columnX = rightX + toolbarWidth / 2 <= canvasSize.width - canvasInset
            ? rightX
            : max(leftX, minimumColumnX)

        let minimumActionX = canvasInset + actionBarWidth / 2
        let maximumActionX = canvasSize.width - canvasInset - actionBarWidth / 2
        var actionX = min(
            max(selection.maxX - actionBarWidth / 2, minimumActionX),
            maximumActionX
        )

        if columnX > selection.midX {
            columnX = min(
                max(columnX, actionX + actionBarWidth / 2 + toolbarGap + toolbarWidth / 2),
                maximumColumnX
            )
            actionX = max(
                min(actionX, columnX - toolbarWidth / 2 - toolbarGap - actionBarWidth / 2),
                minimumActionX
            )
        } else {
            columnX = max(
                min(columnX, actionX - actionBarWidth / 2 - toolbarGap - toolbarWidth / 2),
                minimumColumnX
            )
            actionX = min(
                max(actionX, columnX + toolbarWidth / 2 + toolbarGap + actionBarWidth / 2),
                maximumActionX
            )
        }

        let columnY = min(max(selection.midY, 130), canvasSize.height - 130)
        let bottomY = selection.maxY + selectionGap + actionBarHeight / 2
        let topY = selection.minY - selectionGap - actionBarHeight / 2
        let actionY = bottomY + actionBarHeight / 2 <= canvasSize.height
            ? bottomY
            : max(topY, actionBarHeight / 2 + canvasInset)

        return (
            column: CGPoint(x: columnX, y: columnY),
            actionBar: CGPoint(x: actionX, y: actionY)
        )
    }

}

/// The four corners of a selection, used to draw viewfinder-style brackets
/// that echo the app icon's dashed-frame motif.
private enum SelectionCorner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight

    /// The bracket's vertex and its two arm endpoints, each arm running
    /// `armLength` inward along one edge of the selection from the true corner.
    func points(in selection: CGRect, armLength: CGFloat) -> (elbow: CGPoint, arm1: CGPoint, arm2: CGPoint) {
        switch self {
        case .topLeft:
            let elbow = CGPoint(x: selection.minX, y: selection.minY)
            return (elbow, CGPoint(x: elbow.x + armLength, y: elbow.y), CGPoint(x: elbow.x, y: elbow.y + armLength))
        case .topRight:
            let elbow = CGPoint(x: selection.maxX, y: selection.minY)
            return (elbow, CGPoint(x: elbow.x - armLength, y: elbow.y), CGPoint(x: elbow.x, y: elbow.y + armLength))
        case .bottomLeft:
            let elbow = CGPoint(x: selection.minX, y: selection.maxY)
            return (elbow, CGPoint(x: elbow.x + armLength, y: elbow.y), CGPoint(x: elbow.x, y: elbow.y - armLength))
        case .bottomRight:
            let elbow = CGPoint(x: selection.maxX, y: selection.maxY)
            return (elbow, CGPoint(x: elbow.x - armLength, y: elbow.y), CGPoint(x: elbow.x, y: elbow.y - armLength))
        }
    }
}

private struct CornerBracket: Shape {
    let selection: CGRect
    let corner: SelectionCorner
    private let armLength: CGFloat = 14

    func path(in _: CGRect) -> Path {
        let (elbow, arm1, arm2) = corner.points(in: selection, armLength: armLength)
        var path = Path()
        path.move(to: arm1)
        path.addLine(to: elbow)
        path.addLine(to: arm2)
        return path
    }
}

private struct DesktopImage: View {
    let snapshot: ScreenSnapshot
    let visibleFrame: CGRect

    var body: some View {
        Image(nsImage: snapshot.nsImage)
            .resizable()
            .frame(width: snapshot.frame.width, height: snapshot.frame.height)
            .offset(x: snapshot.frame.minX - visibleFrame.minX, y: visibleFrame.minY - snapshot.frame.minY)
    }
}

private struct DesktopSelectionShape: Shape {
    let selection: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(rect)
        path.addRect(selection)
        return path
    }
}

private struct FloatingToolColumn: View {
    @ObservedObject var model: CaptureOverlayModel
    private let colors = Theme.markerColors
    @State private var hoveredTool: CaptureTool?
    @State private var hoveredColor: NSColor?
    @State private var isUndoHovered = false

    var body: some View {
        VStack(spacing: 2) {
            ForEach(CaptureTool.allCases) { tool in
                Button {
                    model.currentTool = tool
                } label: {
                    Image(systemName: tool.symbolName)
                        .frame(width: 25, height: 25)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.currentTool == tool ? Theme.inkOnInk : Theme.toolGlyph)
                .background(toolBackground(for: tool), in: RoundedRectangle(cornerRadius: 6))
                .onHover { isHovered in
                    hoveredTool = isHovered ? tool : nil
                }
                .cursor(.pointingHand)
                .help(tool.rawValue.capitalized)
            }

            divider

            VStack(spacing: 4) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(0..<2, id: \.self) { column in
                            let color = colors[row * 2 + column]
                            Button {
                                model.currentColor = color
                            } label: {
                                Circle()
                                    .fill(Color(nsColor: color))
                                    .frame(width: 14, height: 14)
                                    .padding(4)
                                    .contentShape(Rectangle())
                                    .background(colorBackground(for: color), in: Circle())
                                    .overlay(
                                        Circle().stroke(Theme.ink, lineWidth: isCurrentColor(color) ? 2 : 0)
                                    )
                                    .overlay(
                                        Circle().stroke(Theme.ink.opacity(0.1), lineWidth: isCurrentColor(color) ? 0 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .onHover { isHovered in
                                hoveredColor = isHovered ? color : nil
                            }
                            .cursor(.pointingHand)
                            .help("Color")
                        }
                    }
                }
            }
            .padding(.vertical, 4)

            ColorPickerButton(color: $model.currentColor, isCustomSelected: !colors.contains(where: isCurrentColor))
                .frame(width: 25, height: 25)
                .cursor(.pointingHand)
                .help("More colors")

            divider

            VStack(spacing: 0) {
                ForEach(StrokeWidth.allCases) { width in
                    Button {
                        model.currentStrokeWidth = width
                    } label: {
                        Capsule()
                            .fill(model.currentStrokeWidth == width ? Theme.ink : Theme.strokeInactive)
                            .frame(width: 20, height: width.rawValue)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .cursor(.pointingHand)
                    .help("Stroke width")
                }
            }
            .frame(height: 25)
            .padding(.vertical, 4)

            divider

            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .frame(width: 25, height: 25)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.quietGlyph)
            .background(isUndoHovered ? Theme.ink.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .onHover { isUndoHovered = $0 }
            .cursor(.pointingHand)
            .help("Undo")
        }
        .padding(6)
        .background(toolColumnBackground)
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .frame(width: 46)
        .cursor(.arrow)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.ink.opacity(0.1))
            .frame(width: 26, height: 1)
            .padding(.vertical, 3)
    }

    private var toolColumnBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 14).fill(Theme.paper.opacity(0.55))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
        )
    }

    private func toolBackground(for tool: CaptureTool) -> Color {
        if model.currentTool == tool {
            return Theme.ink
        }

        return hoveredTool == tool ? Theme.ink.opacity(0.1) : .clear
    }

    private func colorBackground(for color: NSColor) -> Color {
        hoveredColor == color ? Theme.ink.opacity(0.12) : .clear
    }

    private func isCurrentColor(_ color: NSColor) -> Bool {
        guard let currentColor = model.currentColor.usingColorSpace(.sRGB),
              let color = color.usingColorSpace(.sRGB) else {
            return model.currentColor == color
        }

        let tolerance: CGFloat = 0.001
        return abs(currentColor.redComponent - color.redComponent) < tolerance
            && abs(currentColor.greenComponent - color.greenComponent) < tolerance
            && abs(currentColor.blueComponent - color.blueComponent) < tolerance
            && abs(currentColor.alphaComponent - color.alphaComponent) < tolerance
    }
}

private struct TextAnnotationEditor: View {
    @ObservedObject var model: CaptureOverlayModel
    let draft: TextAnnotationDraft
    @FocusState private var isFocused: Bool
    @State private var moveStartPoint: CGPoint?
    @State private var resizeStartWidth: CGFloat?

    private var text: Binding<String> {
        Binding {
            model.textAnnotationDraft?.text ?? ""
        } set: { newValue in
            model.textAnnotationDraft?.text = newValue
        }
    }

    var body: some View {
        let point = model.screenPointToLocal(draft.point)
        let editorWidth = draft.width

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "move.3d")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 10)

                Button {
                    model.commitTextAnnotation()
                } label: {
                    Image(systemName: "checkmark")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .cursor(.pointingHand)
                .help("Apply text")

                Button {
                    model.cancelTextAnnotation()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .cursor(.pointingHand)
                .help("Cancel text")
            }
            .frame(width: editorWidth)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.regularMaterial)
            .gesture(moveGesture)

            ZStack(alignment: .bottomTrailing) {
                TextField("Text", text: text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(Color(nsColor: draft.color))
                    .lineLimit(1...8)
                    .frame(width: editorWidth, alignment: .topLeading)
                    .padding(TextAnnotationLayout.textInsetX)
                    .cursor(.iBeam)
                    .focused($isFocused)
                    .onSubmit {
                        model.commitTextAnnotation()
                    }

                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 4))
                    .offset(x: 11, y: 11)
                    .gesture(resizeGesture)
                    .help("Drag to resize text width")
            }
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(nsColor: draft.color), lineWidth: 1.5)
        )
        .shadow(radius: 5, y: 2)
        .cursor(.arrow)
        .offset(x: point.x, y: point.y)
        .onAppear {
            isFocused = true
        }
        .onExitCommand {
            model.cancelTextAnnotation()
        }
    }

    private var moveGesture: some Gesture {
        DragGesture(coordinateSpace: .named("captureOverlay"))
            .onChanged { value in
                if moveStartPoint == nil {
                    moveStartPoint = model.screenPointToLocal(draft.point)
                }

                guard let moveStartPoint else { return }

                model.setTextDraft(localPoint: CGPoint(
                    x: moveStartPoint.x + value.location.x - value.startLocation.x,
                    y: moveStartPoint.y + value.location.y - value.startLocation.y
                ))
            }
            .onEnded { _ in
                moveStartPoint = nil
            }
    }

    private var resizeGesture: some Gesture {
        DragGesture(coordinateSpace: .named("captureOverlay"))
            .onChanged { value in
                if resizeStartWidth == nil {
                    resizeStartWidth = draft.width
                }

                guard let resizeStartWidth else { return }

                model.setTextDraft(width: resizeStartWidth + value.location.x - value.startLocation.x)
            }
            .onEnded { _ in
                resizeStartWidth = nil
            }
    }
}

private struct ColorPickerButton: NSViewRepresentable {
    @Binding var color: NSColor
    var isCustomSelected: Bool

    func makeNSView(context: Context) -> NSColorWell {
        let colorWell = OverlayColorWell(frame: .zero)
        colorWell.color = color
        colorWell.isCustomSelected = isCustomSelected
        colorWell.isBordered = false
        colorWell.setAccessibilityLabel("More colors")
        colorWell.onActivate = context.coordinator.beginTrackingColorPanel
        colorWell.target = context.coordinator
        colorWell.action = #selector(Coordinator.colorDidChange(_:))
        return colorWell
    }

    func updateNSView(_ nsView: NSColorWell, context: Context) {
        if let colorWell = nsView as? OverlayColorWell {
            colorWell.onActivate = context.coordinator.beginTrackingColorPanel
            colorWell.isCustomSelected = isCustomSelected
        }

        if nsView.color != color {
            nsView.color = color
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(color: $color)
    }

    final class Coordinator: NSObject {
        private var color: Binding<NSColor>
        private var colorPanelObserver: NSObjectProtocol?

        init(color: Binding<NSColor>) {
            self.color = color
        }

        deinit {
            if let colorPanelObserver {
                NotificationCenter.default.removeObserver(colorPanelObserver)
            }
        }

        @objc func colorDidChange(_ sender: NSColorWell) {
            color.wrappedValue = sender.color
        }

        func beginTrackingColorPanel() {
            let panel = NSColorPanel.shared
            panel.color = color.wrappedValue

            if colorPanelObserver == nil {
                colorPanelObserver = NotificationCenter.default.addObserver(
                    forName: NSColorPanel.colorDidChangeNotification,
                    object: panel,
                    queue: .main
                ) { [weak self] notification in
                    guard let panel = notification.object as? NSColorPanel else { return }
                    self?.color.wrappedValue = panel.color
                }
            }
        }
    }

    private final class OverlayColorWell: NSColorWell {
        var onActivate: (() -> Void)?
        var isCustomSelected: Bool = false {
            didSet {
                guard oldValue != isCustomSelected else { return }
                needsDisplay = true
            }
        }
        private var colorPanelCloseObserver: NSObjectProtocol?
        private weak var blockedMarkupWindow: NSWindow?

        override var intrinsicContentSize: NSSize {
            NSSize(width: 25, height: 25)
        }

        deinit {
            unblockMarkupWindow()
        }

        override func mouseDown(with event: NSEvent) {
            onActivate?()
            presentColorPanel()
            super.mouseDown(with: event)
            presentColorPanel()
        }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            bounds.fill()

            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            let ringWidth: CGFloat = 3
            let ringDiameter = min(bounds.width, bounds.height) - 6
            let ringOuterRadius = ringDiameter / 2

            drawRainbowRing(center: center, outerRadius: ringOuterRadius, lineWidth: ringWidth)

            let innerDiameter = ringDiameter - ringWidth * 2 - 3
            let innerRect = NSRect(
                x: center.x - innerDiameter / 2,
                y: center.y - innerDiameter / 2,
                width: innerDiameter,
                height: innerDiameter
            )
            let innerPath = NSBezierPath(ovalIn: innerRect)

            if let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -0.6), blur: 1.8, color: NSColor.black.withAlphaComponent(0.22).cgColor)
                color.setFill()
                innerPath.fill()
                context.restoreGState()
            }

            NSColor.white.withAlphaComponent(0.9).setStroke()
            innerPath.lineWidth = 0.8
            innerPath.stroke()

            if isCustomSelected {
                let haloRadius = ringOuterRadius + 1.5
                let haloPath = NSBezierPath(ovalIn: NSRect(
                    x: center.x - haloRadius,
                    y: center.y - haloRadius,
                    width: haloRadius * 2,
                    height: haloRadius * 2
                ))
                color.setStroke()
                haloPath.lineWidth = 2
                haloPath.stroke()
            }
        }

        private func drawRainbowRing(center: NSPoint, outerRadius: CGFloat, lineWidth: CGFloat) {
            let strokeRadius = outerRadius - lineWidth / 2
            let segmentCount = 90

            for i in 0..<segmentCount {
                let startAngle = CGFloat(i) / CGFloat(segmentCount) * 360
                let endAngle = CGFloat(i + 1) / CGFloat(segmentCount) * 360 + 0.5
                let hue = CGFloat(i) / CGFloat(segmentCount)

                let segment = NSBezierPath()
                segment.appendArc(withCenter: center, radius: strokeRadius, startAngle: startAngle, endAngle: endAngle)
                segment.lineWidth = lineWidth
                segment.lineCapStyle = .butt
                NSColor(calibratedHue: hue, saturation: 0.75, brightness: 0.92, alpha: 1).setStroke()
                segment.stroke()
            }
        }

        private func presentColorPanel() {
            let panel = NSColorPanel.shared
            // HeyCast is never the active app during a capture.
            panel.hidesOnDeactivate = false
            panel.level = NSWindow.Level(rawValue: max(NSWindow.Level.screenSaver.rawValue + 1, NSWindow.Level.modalPanel.rawValue))
            panel.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle])
            Self.position(panel, over: window)
            panel.orderFrontRegardless()
            blockMarkupWindow(until: panel)
        }

        private static func position(_ panel: NSPanel, over window: NSWindow?) {
            let referenceFrame = window?.frame ?? panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
            guard let referenceFrame else { return }

            let panelSize = panel.frame.size
            let origin = NSPoint(
                x: referenceFrame.midX - panelSize.width / 2,
                y: referenceFrame.midY - panelSize.height / 2
            )
            panel.setFrameOrigin(origin)
        }

        private func blockMarkupWindow(until panel: NSColorPanel) {
            blockedMarkupWindow = window
            blockedMarkupWindow?.ignoresMouseEvents = true

            if let colorPanelCloseObserver {
                NotificationCenter.default.removeObserver(colorPanelCloseObserver)
            }

            colorPanelCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: panel,
                queue: .main
            ) { [weak self] _ in
                self?.unblockMarkupWindow()
            }
        }

        private func unblockMarkupWindow() {
            blockedMarkupWindow?.ignoresMouseEvents = false
            blockedMarkupWindow = nil

            if let colorPanelCloseObserver {
                NotificationCenter.default.removeObserver(colorPanelCloseObserver)
                self.colorPanelCloseObserver = nil
            }
        }
    }
}

private struct FloatingActionBar: View {
    @ObservedObject var model: CaptureOverlayModel
    @State private var hoveredAction: Action?

    var body: some View {
        HStack(spacing: 4) {
            Button {
                model.onCopy?()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Copy")
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 3) {
                        Keycap(symbol: "\u{2318}", inverted: true)
                        Keycap(symbol: "C", inverted: true)
                    }
                }
                .foregroundStyle(Theme.inkOnInk)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 9))
            .cursor(.pointingHand)
            .help("Copy")

            Rectangle()
                .fill(Theme.ink.opacity(0.1))
                .frame(width: 1, height: 20)
                .padding(.horizontal, 2)

            Button {
                model.onSave?()
            } label: {
                Image(systemName: "square.and.arrow.down")
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.quietGlyph)
            .background(actionBackground(.save), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hoveredAction = $0 ? .save : nil }
            .cursor(.pointingHand)
            .help("Save")

            Button {
                model.onCancel?()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.quietGlyph.opacity(0.85))
            .background(actionBackground(.cancel), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hoveredAction = $0 ? .cancel : nil }
            .cursor(.pointingHand)
            .help("Discard")
        }
        .buttonStyle(.plain)
        .padding(6)
        .background(actionBarBackground)
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .cursor(.arrow)
    }

    private var actionBarBackground: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 12).fill(Theme.paper.opacity(0.55))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.white.opacity(0.5), lineWidth: 1)
        )
    }

    private func actionBackground(_ action: Action) -> Color {
        hoveredAction == action ? Theme.ink.opacity(0.1) : .clear
    }

    private enum Action {
        case save
        case cancel
    }
}

private struct CursorRegionsKey: PreferenceKey {
    static let defaultValue: [CursorRegion] = []

    static func reduce(value: inout [CursorRegion], nextValue: () -> [CursorRegion]) {
        value += nextValue()
    }
}

private extension View {
    /// Reports this view's frame to `CaptureEventView`, which sets the cursor.
    func cursor(_ cursor: OverlayCursor) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(
                key: CursorRegionsKey.self,
                value: [CursorRegion(frame: geometry.frame(in: .named("captureOverlay")), cursor: cursor)]
            )
        })
    }
}
