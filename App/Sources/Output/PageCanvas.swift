import SwiftUI

/// A page as it will be printed, with the frames of a package to move and size. The numbers beside it do the same.
struct PageCanvas: View {
    @Bindable var model: PrintModel
    let name: (UInt64) -> String

    var body: some View {
        GeometryReader { space in
            if let picture = model.picture {
                let part = min(space.size.width / picture.size.width, space.size.height / picture.size.height)
                let size = CGSize(width: picture.size.width * part, height: picture.size.height * part)
                Image(uiImage: picture).resizable()
                    .accessibilityElement().accessibilityLabel(model.settings.layout.hasFrames ? "Preview of the page" : "Preview of the first page")
                    .accessibilityIdentifier("print-preview")
                    .contentShape(.rect)
                    .onTapGesture { model.chosen = nil }
                    .overlay(alignment: .topLeading) {
                        if let page = model.pages?.size, page.width > 0 {
                            ForEach(model.frames) { frame in
                                FrameHandle(model: model, frame: frame, scale: size.width / page.width, title: frame.photo.map(name) ?? model.photos.first.map(name) ?? "")
                                    // (a new place: the drag begins from there)
                                    .id("\(frame.id) \(frame.rect)")
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
    }
}

private struct FrameHandle: View {
    let model: PrintModel
    let frame: PrintPages.Frame
    /// Points per inch.
    let scale: Double
    let title: String
    @State private var shift = CGSize.zero
    @State private var growth = CGSize.zero

    private var isChosen: Bool { model.chosen == frame.id }
    private var width: Double { max(frame.rect.w * scale + growth.width, 0.2 * scale) }
    private var height: Double { max(frame.rect.h * scale + growth.height, 0.2 * scale) }

    var body: some View {
        Rectangle()
            .strokeBorder(isChosen ? Color.accentColor : .gray.opacity(0.6), lineWidth: isChosen ? 2 : 1)
            .contentShape(.rect)
            .frame(width: width, height: height)
            .overlay(alignment: .bottomTrailing) { if isChosen { corner.offset(x: Design.row / 2, y: Design.row / 2) } }
            .offset(x: frame.rect.x * scale + shift.width, y: frame.rect.y * scale + shift.height)
            // (a frame that came back to its old place)
            .onChange(of: model.picture) { (shift, growth) = (.zero, .zero) }
            .onTapGesture { model.chosen = frame.id }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged {
                        model.chosen = frame.id
                        shift = $0.translation
                    }
                    .onEnded { _ in
                        model.move(frame, x: max(0, frame.rect.x + shift.width / scale), y: max(0, frame.rect.y + shift.height / scale), snaps: true)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(PrintLength.text(frame.rect.w, frame.rect.h))
            .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("print-frame")
            .accessibilityAction { model.chosen = frame.id }
            .accessibilityAction(named: "Remove") { model.remove(frame) }
    }

    private var corner: some View {
        Circle().fill(Color.accentColor).stroke(.white, lineWidth: 2).frame(width: 16, height: 16)
            .frame(width: Design.row, height: Design.row)
            .contentShape(.rect)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { growth = $0.translation }
                    .onEnded { _ in model.resize(frame, width: width / scale, height: height / scale, snaps: true) }
            )
            .accessibilityHidden(true)
    }
}

/// Inches in the person's unit.
nonisolated enum PrintLength {
    static var isMetric: Bool { Locale.current.measurementSystem != .us }
    static var unit: String { isMetric ? "cm" : "in" }
    static func shown(_ inches: Double) -> Double { isMetric ? inches * 2.54 : inches }
    static func inches(_ shown: Double) -> Double { isMetric ? shown / 2.54 : shown }

    static func text(_ inches: Double) -> String { shown(inches).formatted(.number.precision(.fractionLength(0...2))) + " " + unit }
    static func text(_ width: Double, _ height: Double) -> String {
        let number = { (inches: Double) in shown(inches).formatted(.number.precision(.fractionLength(0...1))) }
        return "\(number(width)) × \(number(height)) \(unit)"
    }

    /// Usual print sizes, in inches.
    static var sizes: [CGSize] {
        let sizes: [(Double, Double)] = isMetric ? [(13, 18), (10, 15), (9, 13), (6, 9), (3.5, 4.5)] : [(8, 10), (5, 7), (4, 6), (2.5, 3.5), (2, 2)]
        return sizes.map { CGSize(width: inches($0.0), height: inches($0.1)) }
    }
}
