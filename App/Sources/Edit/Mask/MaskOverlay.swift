import LightCraftBridge
import SwiftUI

/// Pins, handles and the brush over the photo.
struct MaskOverlay: View {
    let editor: EditorModel
    @State private var canvas = StrokeCanvas()
    private var tool: MaskTool { editor.masks }

    var body: some View {
        @Bindable var tool = tool
        ZStack {
            StrokeCanvasView(canvas: canvas, editor: editor)
            Group {
                if tool.hand != .brush { marks }
                if let area = tool.area { AreaMark(from: editor.onScreen(area.from), to: editor.onScreen(area.to)) }
                if tool.hand == .brush, tool.palette == nil, !tool.preview.isShown, let tip = tool.painter.tip ?? editor.hover {
                    BrushRing(
                        at: tip, radius: (tool.painter.isPainting ? tool.painter.size : tool.brush.size) * editor.longEdgeOnScreen,
                        feather: tool.brush.feather, erases: tool.erases)
                }
                BrushPreviewMark(
                    preview: tool.preview, editor: editor, brush: tool.brush, painter: tool.painter, palette: tool.palette, display: tool.display,
                    erases: tool.erases)
            }
            .allowsHitTesting(false)
            if let palette = tool.palette {
                PencilPalette(at: palette, brush: $tool.brush, erases: $tool.erases, preview: tool.preview, close: { tool.palette = nil }) { maskMenu }
            }
        }
        .animation(.snappy(duration: 0.15), value: tool.palette)
        .onAppear {
            tool.painter.canvas = canvas
            editor.isDrawing = tool.hand == .brush
            editor.grabs = { [weak tool] in tool?.grabs($0) ?? false }
            editor.onTouch = { [weak tool] in tool?.touch($0) }
            editor.pencil.onAction = { [weak tool] in tool?.act($0, at: $1) ?? false }
            editor.pencil.onLatePressure = { [weak tool] in tool?.painter.correct($0, $1) }
            editor.overlay = tool.overlay
        }
        .onChange(of: tool.overlay) { editor.overlay = tool.overlay }
        .onChange(of: editor.photo) {
            tool.painter.cancel()
            canvas.clear()
            (tool.hand, tool.component, tool.note, tool.palette, tool.hidesMasks) = (nil, nil, nil, nil, false)
        }
        // The engine's picture has the stroke now.
        .onChange(of: pictureID) { if canvas.isWaiting { canvas.clear() } }
        .onKeyPress(.escape) {
            guard tool.hand != nil else { return .ignored }
            tool.hand = nil
            return .handled
        }
    }

    private var pictureID: ObjectIdentifier? { (editor.detail?.image ?? editor.picture).map { ObjectIdentifier($0) } }

    private var maskMenu: some View {
        HStack {
            Menu(tool.mask?.name ?? String(localized: "Masks"), systemImage: "circle.dashed") {
                ForEach(tool.masks) { mask in Button(translated(mask.name)) { editor.library.run(.selectMask(mask.id)) } }
            }
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { editor.library.run(.undo) }.labelStyle(.iconOnly)
                .disabled(editor.library.history.undo == nil)
        }
    }

    @ViewBuilder private var marks: some View {
        if let gradient = tool.gradient, let scale = tool.scale { GradientMark(editor: editor, gradient: gradient, scale: scale) }
        ForEach(Array(tool.pins.enumerated()), id: \.offset) { _, pin in
            let isOn = pin.mask.id == tool.mask?.id
            // (the selected gradient's pin is one of its handles)
            if !(isOn && pin.component == tool.componentIndex && tool.gradient != nil) {
                Circle().fill(isOn ? Color.accentColor : .white).frame(width: 14, height: 14)
                    .overlay(Circle().stroke(.black.opacity(0.6), lineWidth: 1))
                    .opacity(pin.mask.visible ? 1 : 0.4)
                    .position(pin.at)
                    .accessibilityElement()
                    .accessibilityLabel(translated(pin.mask.name))
                    .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { editor.library.run(.selectMask(pin.mask.id)) }
            }
        }
    }
}

/// A gradient's lines and what one takes hold of.
private struct GradientMark: View {
    let editor: EditorModel
    let gradient: Gradient
    let scale: PhotoScale

    var body: some View {
        let lines = gradient.outlines(on: scale).map { (points: editor.onScreen(photo: $0.points, .mask), soft: $0.soft) }
        let handles = editor.masks.handles(of: gradient)
        Canvas { context, _ in
            for line in lines {
                var path = Path()
                var isDown = false
                for point in line.points {
                    // (a strong lens correction leaves some points without a place)
                    guard let point else {
                        isDown = false
                        continue
                    }
                    if isDown { path.addLine(to: point) } else { path.move(to: point) }
                    isDown = true
                }
                context.stroke(path, with: .color(.black.opacity(0.45)), lineWidth: 3)
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 1.2, dash: line.soft ? [5, 5] : []))
            }
            for (handle, at) in handles {
                let r = handle == .body ? 8.0 : 6
                let dot = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
                context.fill(dot, with: .color(handle == .body ? .accentColor : .white))
                context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
                if handle == .turn { context.draw(Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90"), in: CGRect(x: at.x + 9, y: at.y - 8, width: 16, height: 16)) }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct AreaMark: View {
    let from: CGPoint
    let to: CGPoint

    var body: some View {
        Rectangle().stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])).shadow(radius: 1)
            .frame(width: max(abs(to.x - from.x), 2), height: max(abs(to.y - from.y), 2))
            .position(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
    }
}
