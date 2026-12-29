import LightCraftBridge
import SwiftUI

/// The photo's tones. Dragging a part of it sideways moves that part's slider.
struct HistogramView: View {
    let editor: EditorModel
    let develop: Develop
    var height = 92.0
    @State private var dragged: (zone: HistogramZone, from: Double)?
    private var library: LibraryModel { editor.library }

    var body: some View {
        GeometryReader { box in
            let shown = dragged?.zone
            let histogram = editor.histogram
            Canvas { context, size in draw(histogram, shown, context, size) }
                .contentShape(.rect)
                .gesture(drag(box.size.width))
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { library.reset(HistogramZone(at: $0.location.x / box.size.width).control) })
        }
        .frame(height: height)
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 6))
        .overlay(alignment: .topLeading) { if let dragged { label(dragged.zone) } }
        .accessibilityElement()
        .accessibilityLabel("Histogram")
        .accessibilityHint("Shows the photo's tones. The Light sliders change them.")
        .accessibilityIdentifier("histogram")
        .overlay(alignment: .topTrailing) { clipping }
    }

    private var clipping: some View {
        let isOn = editor.adjust.showsClipping
        return Button { editor.showClipping(!isOn) } label: {
            Image(systemName: isOn ? "exclamationmark.triangle.fill" : "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(width: Design.row, height: Design.row).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .help("Show Clipping")
        .accessibilityLabel("Show Clipping")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("clipping")
    }

    private func label(_ zone: HistogramZone) -> some View {
        let control = develop.control(zone.control)
        let value = (control?.value ?? 0).formatted(.number.precision(.fractionLength(Int(control?.decimals ?? 0))))
        return Text(verbatim: "\(translated(control?.label ?? "")) \(value)").font(.caption).monospacedDigit().padding(6)
    }

    private func drag(_ width: Double) -> PanelDrag {
        PanelDrag(onlySideways: true) { start in
            let zone = HistogramZone(at: start.x / width)
            guard let control = develop.control(zone.control) else { return }
            dragged = (zone, control.value)
            library.beginDrag()
            if zone == .whites || zone == .blacks { editor.overlay = .clipping }
        } onMoved: { _, way in
            guard let dragged, let control = develop.control(dragged.zone.control) else { return }
            let value = dragged.from + way.width / width * (control.max - control.min)
            library.set(control.id, to: ((value / control.step).rounded() * control.step).clamped(to: control.min...control.max))
        } onEnded: {
            guard dragged != nil else { return }
            dragged = nil
            library.endDrag()
            editor.overlay = editor.adjust.restingOverlay
        }
    }

    private func draw(_ histogram: [Float], _ zone: HistogramZone?, _ context: GraphicsContext, _ size: CGSize) {
        if let range = zone?.range {
            let band = CGRect(x: range.lowerBound * size.width, y: 0, width: (range.upperBound - range.lowerBound) * size.width, height: size.height)
            context.fill(Path(band), with: .color(.white.opacity(0.12)))
        }
        guard histogram.count >= 6 else { return }
        let bins = histogram.count / 3
        var context = context
        context.blendMode = .plusLighter
        let colors = [Color(red: 0.75, green: 0.1, blue: 0.1), Color(red: 0.1, green: 0.6, blue: 0.15), Color(red: 0.12, green: 0.25, blue: 0.8)]
        for (channel, color) in colors.enumerated() {
            var area = Path()
            area.move(to: CGPoint(x: 0, y: size.height))
            for bin in 0..<bins {
                let height = Double(histogram[channel * bins + bin])
                area.addLine(to: CGPoint(x: Double(bin) / Double(bins - 1) * size.width, y: (1 - height) * size.height))
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(color))
        }
    }
}
