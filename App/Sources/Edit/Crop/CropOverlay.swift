import LightCraftBridge
import SwiftUI

/// The crop tool on the photo. It covers the loupe with a stage of its own, because here the crop stands still and the
/// photo turns and moves under it; for perspective lines the loupe shows through.
struct CropOverlay: View {
    let editor: EditorModel
    private var tool: CropTool { editor.crop }

    var body: some View {
        ZStack(alignment: .bottom) {
            if tool.drawsGuides {
                PerspectiveGuides(editor: editor)
            } else if editor.isWholePhoto, let picture = editor.picture?.image, let crop = tool.crop {
                CropStage(tool: tool, picture: picture, crop: crop)
                if tool.drawsBox {
                    Label("Drag over the part to keep.", systemImage: "hand.draw").font(.footnote.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 10).background(.black.opacity(0.6), in: .capsule).padding(.bottom, 16)
                        .allowsHitTesting(false)
                } else {
                    AngleDial(value: tool.seenAngle, onChange: tool.setAngle) { $0 ? tool.beginTurn() : tool.endTurn() }
                        .padding(.bottom, 8)
                }
            }
        }
        .task(id: editor.photo) {
            // (the photo's edits arrive a moment after the photo)
            while editor.library.develop?.photo != editor.photo, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
            await tool.enter()
        }
    }
}

private struct CropStage: View {
    let tool: CropTool
    let picture: CGImage
    let crop: Edits.Crop

    var body: some View {
        GeometryReader { space in
            // (room for the handles, and for the dial below)
            let stage = CGRect(x: 28, y: 28, width: max(space.size.width - 56, 40), height: max(space.size.height - 56 - 64, 40))
            let photo = CGSize(width: picture.width, height: picture.height)
            let fitted = tool.drawsBox ? CropFrame(wholeOf: crop, photo: photo, in: stage) : CropFrame(crop, photo: photo, in: stage)
            let frame = tool.held ?? fitted
            let rect = frame.rect(crop.geometry.rect)
            // While the photo is moved its crop stands still; while a side is pulled the photo does.
            let shift = tool.isMoving ? CGSize(width: stage.midX - rect.midX, height: stage.midY - rect.midY) : .zero
            let shown = rect.offsetBy(dx: shift.width, dy: shift.height)
            ZStack {
                Design.surround
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .frame(width: frame.photoSize.width, height: frame.photoSize.height)
                    .rotationEffect(.degrees(frame.seen(crop.geometry.angle)))
                    .position(x: frame.middle.x + shift.width, y: frame.middle.y + shift.height)
                Outside(hole: shown).fill(.black.opacity(tool.isTouched ? 0.45 : 0.72), style: FillStyle(eoFill: true))
                CropLines(rect: shown, guide: tool.isTouched && tool.isTurning ? .grid : tool.guide)
                CropTouches(tool: tool, layout: frame, rect: shown)
                    .accessibilityElement()
                    .accessibilityIdentifier("crop-stage")
                    .accessibilityLabel("Crop")
                    .accessibilityValue(size)
            }
            .animation(tool.isTouched ? nil : .snappy, value: fitted)
            .animation(.easeOut(duration: 0.15), value: tool.isTouched)
        }
        .clipped()
    }

    private var size: Text {
        let r = crop.geometry.rect
        let percent = ((r.x1 - r.x0) * (r.y1 - r.y0)).formatted(.percent.precision(.fractionLength(0)))
        return Text("\(percent) of the photo, turned by \(tool.seenAngle.formatted(.number.precision(.fractionLength(1)))) degrees")
    }
}

/// Everything but the crop.
private nonisolated struct Outside: Shape {
    var hole: CGRect

    var animatableData: CGRect.AnimatableData {
        get { hole.animatableData }
        set { hole.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addRect(hole)
        return path
    }
}

private struct CropLines: View {
    let rect: CGRect
    let guide: CropGuide

    var body: some View {
        ZStack {
            Lines(guide: guide).stroke(.white.opacity(0.45), lineWidth: 0.7)
            Rectangle().stroke(.white.opacity(0.9), lineWidth: 1)
            Handles().stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .square))
        }
        .shadow(color: .black.opacity(0.5), radius: 1)
        .frame(width: max(rect.width, 1), height: max(rect.height, 1))
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
    }

    private nonisolated struct Lines: Shape {
        let guide: CropGuide
        func path(in rect: CGRect) -> Path {
            var path = Path()
            for line in guide.lines(rect.size) {
                path.move(to: CGPoint(x: line.from.x * rect.width, y: line.from.y * rect.height))
                path.addLine(to: CGPoint(x: line.to.x * rect.width, y: line.to.y * rect.height))
            }
            return path
        }
    }

    private nonisolated struct Handles: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let r = rect.insetBy(dx: -2, dy: -2), arm = min(20, r.width / 4, r.height / 4)
            for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1, 1), (r.maxX, r.maxY, -1, -1), (r.minX, r.maxY, 1, -1)] {
                path.move(to: CGPoint(x: x + dx * arm, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy * arm))
            }
            for (x, y) in [(r.midX, r.minY), (r.midX, r.maxY)] {
                path.move(to: CGPoint(x: x - arm / 2, y: y))
                path.addLine(to: CGPoint(x: x + arm / 2, y: y))
            }
            for (x, y) in [(r.minX, r.midY), (r.maxX, r.midY)] {
                path.move(to: CGPoint(x: x, y: y - arm / 2))
                path.addLine(to: CGPoint(x: x, y: y + arm / 2))
            }
            return path
        }
    }
}

/// One finger or the Pencil pulls a side or moves the photo; two turn and zoom it. Double-tap finishes.
private struct CropTouches: UIViewRepresentable {
    let tool: CropTool
    let layout: CropFrame
    let rect: CGRect

    func makeCoordinator() -> Hands { Hands(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(), hands = context.coordinator
        let pan = UIPanGestureRecognizer(target: hands, action: #selector(Hands.pan))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: hands, action: #selector(Hands.pinch))
        let turn = UIRotationGestureRecognizer(target: hands, action: #selector(Hands.turn))
        let done = UITapGestureRecognizer(target: hands, action: #selector(Hands.done))
        done.numberOfTapsRequired = 2
        for gesture in [pan, pinch, turn, done] {
            gesture.delegate = hands
            view.addGestureRecognizer(gesture)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.touches = self }

    final class Hands: NSObject, UIGestureRecognizerDelegate {
        var touches: CropTouches
        private var handle = CropHandle.move
        private var from = CGPoint.zero
        private var down = CGPoint.zero
        private var fingers = 0

        init(_ touches: CropTouches) { self.touches = touches }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if gesture is UIPanGestureRecognizer, gesture.numberOfTouches == 0 { down = touch.location(in: gesture.view) }
            return true
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(gesture is UIPanGestureRecognizer) && !(other is UIPanGestureRecognizer)
        }

        @objc func pan(_ pan: UIPanGestureRecognizer) {
            let tool = touches.tool
            if tool.drawsBox {
                switch pan.state {
                case .began:
                    from = down
                    tool.beginBox(touches.layout)
                case .changed: tool.drawBox(from: from, to: pan.location(in: pan.view))
                case .ended, .cancelled, .failed: tool.endDrag()
                default: break
                }
                return
            }
            switch pan.state {
            case .began:
                // (the gesture begins some points after the finger did)
                from = down
                handle = CropFrame.handle(at: from, of: touches.rect)
                tool.beginDrag(touches.layout, handle)
                tool.drag(handle, from: from, to: pan.location(in: pan.view))
            case .changed: tool.drag(handle, from: from, to: pan.location(in: pan.view))
            case .ended, .cancelled, .failed: tool.endDrag()
            default: break
            }
        }

        @objc func pinch(_ pinch: UIPinchGestureRecognizer) { follow(pinch) { touches.tool.turn(zoom: pinch.scale) } }
        @objc func turn(_ turn: UIRotationGestureRecognizer) { follow(turn) { touches.tool.turn(degrees: Double(turn.rotation) * 180 / Double.pi) } }

        /// Pinch and rotation make one change together.
        private func follow(_ gesture: UIGestureRecognizer, _ change: () -> Void) {
            guard !touches.tool.drawsBox else { return }
            switch gesture.state {
            case .began:
                fingers += 1
                touches.tool.beginTurn()
                change()
            case .changed: change()
            case .ended, .cancelled, .failed:
                fingers = max(0, fingers - 1)
                if fingers == 0 { touches.tool.endTurn() }
            default: break
            }
        }

        @objc func done() { touches.tool.finish() }

        nonisolated deinit {}
    }
}

/// A ruler that is pulled past the mark, 8 points to the degree.
struct AngleDial: View {
    /// Degrees, -45 to 45.
    let value: Double
    let onChange: (Double) -> Void
    let onDrag: (Bool) -> Void

    @State private var start: Double?
    private static let perDegree = 8.0

    var body: some View {
        VStack(spacing: 2) {
            Text("\(value.formatted(.number.precision(.fractionLength(1))))°")
                .font(.footnote.monospacedDigit().bold())
                .foregroundStyle(value == 0 ? Color.primary : .yellow)
            Canvas { context, size in
                for degree in -45...45 {
                    let x = size.width / 2 + (Double(degree) + value) * Self.perDegree
                    guard x > 0, x < size.width else { continue }
                    let isMain = degree % 5 == 0, height = isMain ? 14.0 : 8
                    let fade = 1 - abs(x / size.width - 0.5) * 1.8
                    var line = Path()
                    line.move(to: CGPoint(x: x, y: 4))
                    line.addLine(to: CGPoint(x: x, y: 4 + height))
                    context.stroke(line, with: .color(.white.opacity((isMain ? 0.95 : 0.55) * max(fade, 0))), lineWidth: degree == 0 ? 2.5 : 1)
                }
                context.fill(Path(CGRect(x: size.width / 2 - 1, y: 0, width: 2, height: 22)), with: .color(.yellow))
            }
            .frame(width: 300, height: 26)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.black.opacity(0.55), in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    if start == nil {
                        start = value
                        onDrag(true)
                    }
                    let angle = ((start ?? 0) + drag.translation.width / Self.perDegree).clamped(to: -45...45)
                    onChange(abs(angle) < 0.4 ? 0 : (angle * 10).rounded() / 10)
                }
                .onEnded { _ in
                    start = nil
                    onDrag(false)
                }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
        .sensoryFeedback(.alignment, trigger: value == 0) { $1 && start != nil }
        .sensoryFeedback(.selection, trigger: Int(value.rounded())) { _, _ in start != nil }
        .focusable()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { key in
            onChange((value + (key.key == .rightArrow ? 0.1 : -0.1) * (key.modifiers.contains(.shift) ? 10 : 1)).clamped(to: -45...45))
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: Binding { value } set: { onChange($0) }, in: -45...45, step: 0.1) { Text("Angle") }
                .accessibilityValue(Text(value.formatted(.number.precision(.fractionLength(0...1)))))
        }
        .accessibilityIdentifier("angle-dial")
    }
}

/// Up to four lines along edges that should be level or plumb.
private struct PerspectiveGuides: View {
    let editor: EditorModel
    @State private var drawn: (line: Int?, from: Position, to: Position)?

    private var lines: [(Position, Position)] {
        (editor.library.edits?.geometry.guides ?? []).compactMap { line in
            guard line.count == 2 else { return nil }
            let ends = editor.map?.fromPhoto(space: .guide, points: line.map { Position(x: $0.x, y: $0.y) }) ?? []
            guard ends.count == 2, let a = ends[0], let b = ends[1] else { return nil }
            return (a, b)
        }
    }

    var body: some View {
        let shown = lines.enumerated().filter { $0.offset != drawn?.line }.map(\.element) + (drawn.map { [($0.from, $0.to)] } ?? [])
        Canvas { context, _ in
            for line in shown {
                let a = editor.onScreen(line.0), b = editor.onScreen(line.1)
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(.black.opacity(0.6)), lineWidth: 4)
                context.stroke(path, with: .color(.yellow), lineWidth: 1.5)
                for p in [a, b] {
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)), with: .color(.black.opacity(0.6)))
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(.yellow))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityLabel("Perspective lines")
        .accessibilityValue("\(lines.count) of 4")
        .onAppear { editor.onTouch = touch }
        .onDisappear { if editor.tool == .crop { editor.onTouch = nil } }
    }

    private func touch(_ touch: LoupeTouch) {
        let p = touch.position
        switch touch.phase {
        case .began:
            let ends = lines.enumerated().flatMap { [(($0.offset, false), editor.onScreen($0.element.0)), (($0.offset, true), editor.onScreen($0.element.1))] }
            if let (line, isEnd) = nearest(touch.location, ends) {
                drawn = (line, isEnd ? lines[line].0 : lines[line].1, p)
            } else {
                drawn = (nil, p, p)
            }
        case .moved: drawn?.to = p
        case .cancelled: drawn = nil
        case .ended:
            guard let drawn else { return }
            self.drawn = nil
            guard hypot((p.x - drawn.from.x) * editor.frame.width, (p.y - drawn.from.y) * editor.frame.height) > 24 else { return }
            var all = lines
            if let line = drawn.line { all.remove(at: line) }
            all.append((drawn.from, p))
            let kept = all.suffix(4).map { line in (editor.onPhoto([line.0, line.1], .guide)) }.filter { $0.count == 2 }.map { ($0[0], $0[1]) }
            editor.library.run(.guides(kept))
        }
    }
}
