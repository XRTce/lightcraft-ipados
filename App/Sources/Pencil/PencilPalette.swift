import SwiftUI

nonisolated enum PalettePlace {
    static let size = CGSize(width: 280, height: 284)

    /// Beside the tip, not under the hand, and always whole.
    static func frame(at tip: CGPoint, in space: CGSize) -> CGRect {
        let w = size.width, h = size.height
        let x = (tip.x - w / 2 - 24).clamped(to: w / 2 + 8...max(space.width - w / 2 - 8, w / 2 + 8))
        let y = tip.y.clamped(to: h / 2 + 8...max(space.height - h / 2 - 8, h / 2 + 8))
        return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }
}

/// The small palette at the Pencil's tip. A squeeze opens it, a stroke, a second squeeze or the cross closes it.
struct PencilPalette<Extras: View>: View {
    let at: CGPoint
    @Binding var brush: Brush
    /// `nil`: this brush cannot erase.
    var erases: Binding<Bool>?
    let preview: BrushPreview
    let close: () -> Void
    @ViewBuilder let extras: () -> Extras

    var body: some View {
        GeometryReader { space in
            let frame = PalettePlace.frame(at: at, in: space.size)
            VStack(spacing: 4) {
                HStack {
                    if let erases {
                        Picker("Brush", selection: erases) {
                            Text("Paint").tag(false)
                            Text("Erase").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    Spacer(minLength: 8)
                    Button("Close", systemImage: "xmark", action: close).labelStyle(.iconOnly).frame(width: Design.row, height: Design.row)
                }
                SizeSlider(size: $brush.size, onDrag: preview.hold)
                ValueSlider(
                    title: String(localized: "Feather"), value: brush.feather, range: 0...100, neutral: 50, fillsFromStart: true, onChange: { brush.feather = $0 }, onDrag: preview.hold)
                if erases != nil {
                    ValueSlider(
                        title: String(localized: "Flow"), value: brush.flow, range: 0...100, neutral: 100, fillsFromStart: true, onChange: { brush.flow = $0 }, onDrag: preview.hold)
                }
                extras().frame(minHeight: Design.row)
            }
            .padding(12)
            .frame(width: frame.width)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .position(x: frame.midX, y: frame.midY)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pencil-palette")
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }
}
