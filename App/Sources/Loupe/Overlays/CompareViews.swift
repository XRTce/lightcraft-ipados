import LightCraftBridge
import SwiftUI

/// A rendered picture with its sharp part, drawn anywhere.
struct PictureDrawing {
    let whole: CGImage?
    let detail: (image: CGImage, part: Part)?

    init(whole: CGImage?, detail: (image: CGImage, part: Part)?) { (self.whole, self.detail) = (whole, detail) }

    /// The loupe's own picture.
    init(whole: LoupePicture?, detail: (image: LoupePicture, part: Part)?) {
        self.whole = whole?.image
        self.detail = detail.flatMap { detail in detail.image.image.map { ($0, detail.part) } }
    }

    func draw(in context: GraphicsContext, _ frame: CGRect, smooth: Bool = true) {
        if let whole { context.draw(image(whole, smooth), in: frame) }
        if let detail {
            let p = detail.part
            let place = CGRect(
                x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height, width: p.width * frame.width, height: p.height * frame.height)
            context.draw(image(detail.image, smooth), in: place)
        }
    }

    private func image(_ image: CGImage, _ smooth: Bool) -> Image {
        Image(decorative: image, scale: 1).interpolation(smooth ? .medium : .none)
    }
}

/// The unedited photo at the zoom and place of the edited one.
struct BeforePicture: View {
    let editor: EditorModel

    var body: some View {
        let picture = PictureDrawing(whole: editor.before, detail: editor.beforeDetail)
        let frame = editor.frame
        Canvas { context, _ in picture.draw(in: context, frame) }
            .accessibilityElement()
            .accessibilityLabel("Photo before editing")
            .accessibilityAddTraits(.isImage)
    }
}

/// Before on the left of a line that can be dragged, the edited photo on its right.
struct SplitCompare: View {
    let editor: EditorModel
    /// Of the loupe's width.
    @State private var place = 0.5
    @State private var from: Double?

    var body: some View {
        GeometryReader { box in
            let x = place * box.size.width
            ZStack(alignment: .topLeading) {
                BeforePicture(editor: editor)
                    .background(Design.surround)
                    .mask(alignment: .leading) { Rectangle().frame(width: x) }
                    .allowsHitTesting(false)
                Text("Before").badge().offset(x: max(0, x - 84)).allowsHitTesting(false)
                handle(box.size, x)
            }
        }
        .accessibilityIdentifier("compare-split")
    }

    private func handle(_ size: CGSize, _ x: Double) -> some View {
        ZStack {
            Rectangle().fill(.white).frame(width: 2)
            Image(systemName: "arrow.left.and.right").font(.footnote.bold()).foregroundStyle(.black)
                .frame(width: 34, height: 34).background(.white, in: .circle)
        }
        .shadow(radius: 3)
        .frame(width: Design.row, height: size.height)
        .contentShape(.rect)
        .hoverEffect()
        .position(x: x, y: size.height / 2)
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged {
                    if from == nil { from = place }
                    place = ((from ?? place) + $0.translation.width / size.width).clamped(to: 0.02...0.98)
                }
                .onEnded { _ in from = nil })
        .accessibilityElement()
        .accessibilityLabel("Compare Line")
        .accessibilityValue(Text(place, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { place = (place + ($0 == .increment ? 0.1 : -0.1)).clamped(to: 0.02...0.98) }
    }
}

struct GridOverlay: View {
    let editor: EditorModel
    let grid: GuideGrid

    var body: some View {
        let frame = editor.frame
        Canvas { context, _ in
            var path = Path()
            for at in grid.lines {
                path.move(to: CGPoint(x: frame.minX + at * frame.width, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.minX + at * frame.width, y: frame.maxY))
                path.move(to: CGPoint(x: frame.minX, y: frame.minY + at * frame.height))
                path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + at * frame.height))
            }
            if grid == .diagonals {
                path.move(to: CGPoint(x: frame.minX, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.maxX, y: frame.maxY))
                path.move(to: CGPoint(x: frame.maxX, y: frame.minY))
                path.addLine(to: CGPoint(x: frame.minX, y: frame.maxY))
            }
            // Seen on light and on dark.
            context.stroke(path, with: .color(.black.opacity(0.35)), lineWidth: 2.5)
            context.stroke(path, with: .color(.white.opacity(0.75)), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What is shown with the photo, none of it part of the edit.
struct ViewMenu: View {
    let editor: EditorModel
    @AppStorage("edit.grid") private var grid = GuideGrid.none
    @AppStorage("edit.showsFocus") private var showsFocus = false
    /// (a toolbar is without the environment for a moment while the window changes its width)
    @Environment(SyncModel.self) private var sync: SyncModel?

    var body: some View {
        @Bindable var editor = editor
        Menu {
            if let sync, !sync.devicesNear.isEmpty {
                Section {
                    ForEach(sync.devicesNear) { device in
                        Button("Continue on \(device.name)", systemImage: device.kind == "Mac" ? "macbook" : "ipad") { Task { await sync.handOver(to: device) } }
                            .accessibilityIdentifier("hand-over")
                    }
                }
            }
            Picker("Compare", selection: $editor.compare) {
                Label("No Comparison", systemImage: "photo").tag(CompareMode.off)
                Label("Side by Side", systemImage: "rectangle.split.2x1").tag(CompareMode.sideBySide)
                Label("Split", systemImage: "square.split.2x1").tag(CompareMode.split)
            }
            Menu("Before Shows", systemImage: "clock.arrow.circlepath") {
                Button("The Photo as Imported") { setBefore(.beforeIsImport) }
                Button("The Photo as It Is Now") { setBefore(.beforeIsNow) }
                Section {
                    Button("Go Back to Before", systemImage: "arrow.left") { setBefore(.applyBefore) }
                    Button("Swap Before and After", systemImage: "arrow.left.arrow.right") { setBefore(.swapBeforeAndAfter) }
                }
            }
            Toggle("Show Clipping", systemImage: "exclamationmark.triangle", isOn: Binding { editor.adjust.showsClipping } set: { editor.showClipping($0) })
            Toggle("Show Focus Point", systemImage: "viewfinder", isOn: $showsFocus)
            Toggle("Soft Proof", systemImage: "printer", isOn: $editor.isProofing)
            Picker("Grid", systemImage: "grid", selection: $grid) {
                ForEach(GuideGrid.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            Label("View", systemImage: "eye")
        }
        .accessibilityIdentifier("view-menu")
    }

    private func setBefore(_ call: Call) {
        Task {
            await editor.library.run(call).value
            editor.invalidate()
        }
    }
}

extension GuideGrid {
    var title: LocalizedStringKey {
        switch self {
        case .none: "None"
        case .thirds: "Thirds"
        case .golden: "Golden Ratio"
        case .squares: "Squares"
        case .diagonals: "Diagonals"
        case .center: "Center"
        }
    }
}
