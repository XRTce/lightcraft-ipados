import SwiftUI

/// A frame around the watermark in the preview that moves it. The controls beside the preview do the same without dragging.
struct WatermarkHandle: View {
    /// Parts of the picture this lies on.
    let box: CGRect
    let moved: (CGSize) -> Void
    @State private var shift = CGSize.zero

    var body: some View {
        GeometryReader { space in
            let size = space.size
            let frame = CGRect(x: box.minX * size.width, y: box.minY * size.height, width: box.width * size.width, height: box.height * size.height)
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(.white, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .shadow(color: .black, radius: 1)
                .frame(width: frame.width + 12, height: frame.height + 12)
                // (a small mark is still a target for a finger)
                .frame(width: max(frame.width + 12, Design.row), height: max(frame.height + 12, Design.row))
                .contentShape(.rect)
                .hoverEffect()
                .position(x: frame.midX + shift.width, y: frame.midY + shift.height)
                .gesture(
                    DragGesture()
                        .onChanged { drag in
                            // (it stays on the picture)
                            shift = CGSize(
                                width: drag.translation.width.clamped(to: -frame.minX...max(-frame.minX, size.width - frame.maxX)),
                                height: drag.translation.height.clamped(to: -frame.minY...max(-frame.minY, size.height - frame.maxY)))
                        }
                        .onEnded { _ in moved(CGSize(width: shift.width / size.width, height: shift.height / size.height)) }
                )
        }
        .accessibilityElement()
        .accessibilityLabel("Watermark")
        .accessibilityHint("Drag to move it.")
        .accessibilityIdentifier("watermark-handle")
    }
}
