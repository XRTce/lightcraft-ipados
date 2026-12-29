import SwiftUI

/// The sliders of a brush. The Remove brush has no flow and density: it repairs fully or not at all.
struct BrushControls: View {
    @Binding var brush: Brush
    var paints = true
    /// `true` when a slider is taken, `false` when it is let go.
    var onDrag: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 4) {
            SizeSlider(size: $brush.size, onDrag: onDrag)
            slider("Feather", $brush.feather)
            if paints {
                slider("Flow", $brush.flow)
                slider("Density", $brush.density)
                Toggle("Keep to Similar Colors", isOn: $brush.autoMask).frame(minHeight: Design.row)
            }
        }
    }

    private func slider(_ title: String.LocalizationValue, _ value: Binding<Double>) -> some View {
        ValueSlider(title: String(localized: title), value: value.wrappedValue, range: 0...100, onChange: { value.wrappedValue = $0 }, onDrag: onDrag)
    }
}

/// The radius of a brush or spot, shown in thousandths of the photo's long edge.
struct SizeSlider: View {
    @Binding var size: Double
    var onDrag: (Bool) -> Void = { _ in }

    var body: some View {
        ValueSlider(
            title: String(localized: "Size"), value: size * 1000, range: Brush.sizes.lowerBound * 1000...Brush.sizes.upperBound * 1000, neutral: 40, fillsFromStart: true,
            step: 0.5, decimals: 0, position: { Brush.position(ofSize: $0 / 1000) }, valueAt: { Brush.size(at: $0) * 1000 },
            onChange: { size = $0 / 1000 }, onDrag: onDrag)
    }
}

extension UIColor {
    /// `0xRRGGBB`
    convenience init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
}
