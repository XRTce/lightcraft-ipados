import LightCraftBridge
import SwiftUI

/// Spots, where their repair comes from, and the brush.
struct RemoveOverlay: View {
    let editor: EditorModel
    @State private var canvas = StrokeCanvas()
    private var tool: RemoveTool { editor.remover }

    var body: some View {
        @Bindable var tool = tool
        ZStack {
            StrokeCanvasView(canvas: canvas, editor: editor)
            Group {
                if !tool.painter.isPainting { if tool.mode.isEye { eyes } else { spots } }
                if tool.palette == nil, !tool.preview.isShown, let tip = tool.painter.tip ?? editor.hover {
                    BrushRing(at: tip, radius: (tool.painter.isPainting ? tool.painter.size : tool.brush.size) * editor.longEdgeOnScreen, feather: tool.brush.feather)
                }
                BrushPreviewMark(preview: tool.preview, editor: editor, brush: tool.brush, painter: tool.painter, palette: tool.palette)
            }
            .allowsHitTesting(false)
            if let palette = tool.palette {
                PencilPalette(at: palette, brush: $tool.brush, preview: tool.preview, close: { tool.palette = nil }) {
                    Picker("Method", selection: Binding { tool.mode } set: { tool.setMode($0) }) {
                        ForEach(RemoveMode.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.15), value: tool.palette)
        .onAppear {
            tool.painter.canvas = canvas
            editor.isDrawing = true
            editor.onTouch = { [weak tool] in tool?.touch($0) }
            editor.pencil.onAction = { [weak tool] in tool?.act($0, at: $1) ?? false }
            editor.overlay = tool.overlay
        }
        .onChange(of: tool.overlay) { editor.overlay = tool.overlay }
        .onChange(of: editor.photo) {
            tool.painter.cancel()
            canvas.clear()
            (tool.note, tool.palette, tool.eye) = (nil, nil, nil)
        }
        .onChange(of: pictureID) { if canvas.isWaiting { canvas.clear() } }
    }

    private var pictureID: ObjectIdentifier? { (editor.detail?.image ?? editor.picture).map { ObjectIdentifier($0) } }

    private var spots: some View {
        ForEach(tool.spots.indices, id: \.self) { index in
            let places = tool.places(of: index), isOn = index == tool.selected
            if isOn, let source = places.source, tool.spots[index].mode != "fill" {
                if let a = places.target.first, let b = source.first {
                    Path { path in
                        path.move(to: a)
                        path.addLine(to: b)
                    }
                    .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
                SpotMark(points: source, radius: places.radius, color: .white, dashed: true)
                if let b = source.first { Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").font(.caption.bold()).foregroundStyle(.white).shadow(radius: 2).position(b) }
            }
            SpotMark(points: places.target, radius: places.radius, color: isOn ? .accentColor : .white.opacity(0.85), width: isOn ? 2 : 1.2)
                .accessibilityElement()
                .accessibilityLabel("Spot \(index + 1)")
                .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { editor.library.run(.selectSpot(index)) }
        }
    }

    private var eyes: some View {
        ForEach(tool.eyes.indices, id: \.self) { index in
            if let place = tool.place(ofEye: index) {
                SpotMark(points: [place.at], radius: place.radius, color: index == tool.eye ? .accentColor : .white)
                    .accessibilityElement()
                    .accessibilityLabel("Eye \(index + 1)")
                    .accessibilityAction { tool.eye = index }
            }
        }
    }
}

/// The outline of a round or painted spot. A painted one is a wide line with a narrower one taken out of it, so a stroke that
/// crosses itself still has one outline.
private struct SpotMark: View {
    let points: [CGPoint]
    let radius: Double
    let color: Color
    var width = 1.5
    var dashed = false

    var body: some View {
        let radius = max(radius, 5)
        if points.count > 1 {
            ZStack {
                line(radius * 2 + width).foregroundStyle(color)
                line(max(radius * 2 - width, 1)).blendMode(.destinationOut)
            }
            .compositingGroup()
            // (a line of its own has no dashes: the source is fainter instead)
            .opacity(dashed ? 0.6 : 1)
            .shadow(color: .black, radius: 1)
        } else if let p = points.first {
            Circle().stroke(color, style: StrokeStyle(lineWidth: width, dash: dashed ? [5, 4] : []))
                .frame(width: radius * 2, height: radius * 2).position(p).shadow(color: .black, radius: 1)
        }
    }

    private func line(_ width: Double) -> some View {
        Path { $0.addLines(points) }.stroke(style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
}
