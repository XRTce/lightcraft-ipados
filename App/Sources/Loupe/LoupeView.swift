import LightCraftBridge
import SwiftUI
import UIKit

/// The photo, zoomed and panned by the system's scroll view and drawn by Metal under it. Tools draw over it in SwiftUI, in the
/// same coordinates, and get their touches from ``EditorModel/onTouch``.
struct LoupeView: UIViewRepresentable {
    let editor: EditorModel

    func makeUIView(context: Context) -> LoupeStage { LoupeStage(editor: editor) }

    func updateUIView(_ view: LoupeStage, context: Context) {
        view.loupe.show(editor.picture, detail: editor.detail, photo: editor.photo)
        view.loupe.setToolInUse(editor.onTouch != nil)
        view.loupe.failure = editor.failure
    }
}

/// The picture's layer with the scroll view that moves it on top.
final class LoupeStage: UIView {
    let loupe: LoupeUIView

    init(editor: EditorModel) {
        loupe = LoupeUIView(editor: editor)
        super.init(frame: .zero)
        clipsToBounds = true
        for view in [loupe.canvas, loupe] {
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    nonisolated deinit {}
}

final class LoupeUIView: UIScrollView, UIScrollViewDelegate {
    private let editor: EditorModel
    let canvas = PictureLayerView()
    /// Stands for the picture in the scroll view, which zooms it; ``canvas`` draws the picture where this is.
    private let picture = UIView()
    private let percent = ZoomBadge()
    private var geometry = LoupeGeometry(bounds: .zero, aspect: 0)
    private var photo: UInt64?
    var failure: String? { didSet { if failure != oldValue { describe() } } }
    /// Runs while the system animates the zoom, which it does not report.
    private var link: CADisplayLink?
    private var isAnimating = false
    private var settle: Task<Void, Never>?
    private var pencil: PencilGestures?
    private lazy var tool = ToolTouchRecognizer { [weak self] in self?.pass($0, $1, $2) }
    private lazy var toolRules = ToolRules { [weak self] in self?.takes($0) ?? false }

    init(editor: EditorModel) {
        self.editor = editor
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .clear
        clipsToBounds = true
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        maximumZoomScale = LoupeGeometry.maximumZoom
        bouncesZoom = true
        addSubview(picture)
        addSubview(percent)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        for (way, by) in [(UISwipeGestureRecognizer.Direction.left, 1), (.right, -1)] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = way
            swipe.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
            addGestureRecognizer(swipe)
            steps[swipe] = by
        }
        rest.addTarget(self, action: #selector(rested))
        rest.minimumPressDuration = 0.25
        addGestureRecognizer(rest)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered)))
        tool.delegate = toolRules
        tool.isEnabled = false
        tool.cancelsTouchesInView = false
        addGestureRecognizer(tool)
        tool.onLatePressure = { [weak editor] in editor?.pencil.onLatePressure?($0, $1) }
        pencil = PencilGestures(editor.pencil, on: self)
        editor.onZoom = { [weak self] in self?.zoom($0) }

        isAccessibilityElement = true
        accessibilityIdentifier = "loupe"
        accessibilityLabel = String(localized: "Photo")
        accessibilityTraits = [.image, .supportsZoom]
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func show(_ image: LoupePicture?, detail: (image: LoupePicture, part: Part)?, photo: UInt64?) {
        if photo != self.photo {
            self.photo = photo
            zoomScale = 1
        }
        if let size = image?.size {
            let aspect = size.width / size.height
            if abs(aspect - geometry.aspect) > 0.002 {
                // (cropped or turned: another picture, seen whole)
                geometry = LoupeGeometry(bounds: bounds.size, aspect: aspect)
                fit(zoom: 1, middle: CGPoint(x: 0.5, y: 0.5))
            }
        }
        canvas.show(image, detail: detail)
        if image != nil, let part = editor.wantedPart, geometry.aspect > 0, bounds.width > 0 {
            editor.wantedPart = nil
            fit(zoom: (1 / max(part.width, part.height, 0.02)).clamped(to: 1...LoupeGeometry.maximumZoom), middle: CGPoint(x: part.x + part.width / 2, y: part.y + part.height / 2))
        }
        describe()
    }

    /// Lay the picture out anew.
    private func fit(zoom: Double, middle: CGPoint) {
        zoomScale = 1
        picture.frame = CGRect(origin: .zero, size: geometry.fitted)
        contentSize = geometry.fitted
        centre()
        if zoom > 1 {
            zoomScale = zoom
            let frame = geometry.frame(zoom: zoom, middle: middle)
            contentOffset = CGPoint(x: -frame.minX, y: -frame.minY)
        }
        report()
    }

    /// A swipe to the right anywhere on the screen goes back since iPadOS 26. Here it paints, pans or moves a slider; the edge
    /// of the screen and the button still go back.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            var next = self.next
            while let responder = next, !(responder is UINavigationController) { next = responder.next }
            navigation = next as? UINavigationController
        }
        navigation?.interactiveContentPopGestureRecognizer?.isEnabled = window == nil
        if window == nil { follow(false) }
        editor.showsHDR = (window?.screen.potentialEDRHeadroom ?? 1) > 1
    }
    private weak var navigation: UINavigationController?

    func setToolInUse(_ on: Bool) {
        tool.isEnabled = on
        if !on { panGestureRecognizer.minimumNumberOfTouches = 1 }
        pinchGestureRecognizer?.cancelsTouchesInView = true
    }

    private func inLoupe(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - contentOffset.x, y: p.y - contentOffset.y) }

    /// Decides at each touch whether it is the tool's or pans.
    private func takes(_ touch: UITouch) -> Bool {
        guard !tool.isTracking else { return true }
        let isPencil = touch.type == .pencil
        // (the second finger of a pan)
        if !isPencil, panGestureRecognizer.numberOfTouches > 0, panGestureRecognizer.minimumNumberOfTouches == 1 { return false }
        let takes = (isPencil || !editor.isDrawing || !PencilSettings.onlyPencilDraws) && editor.grabs?(inLoupe(touch.preciseLocation(in: self))) ?? true
        panGestureRecognizer.minimumNumberOfTouches = takes && !isPencil ? 2 : 1
        return takes
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if geometry.bounds != bounds.size, geometry.aspect > 0, bounds.width > 0 {
            // The iPad was turned or the window resized: the same place of the photo stays in the middle.
            let old = geometry, middle = old.middle(of: editor.frame)
            geometry = LoupeGeometry(bounds: bounds.size, aspect: old.aspect)
            fit(zoom: geometry.zoom(keeping: zoomScale, from: old), middle: middle)
        }
        centre()
        report()
        percent.center = CGPoint(x: bounds.midX, y: bounds.minY + 28)
    }

    private func centre() {
        let inset = UIEdgeInsets(
            top: max(0, (bounds.height - contentSize.height) / 2), left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
        if contentInset != inset { contentInset = inset }
    }

    /// Where the picture is seen. While the system animates, that is not where it will be.
    private var shown: CGRect {
        if isAnimating || isZoomBouncing, let now = picture.layer.presentation(), let view = layer.presentation() {
            return now.frame.offsetBy(dx: -view.bounds.minX, dy: -view.bounds.minY)
        }
        return picture.frame.offsetBy(dx: -contentOffset.x, dy: -contentOffset.y)
    }

    private func report() {
        let shown = shown
        canvas.move(to: shown)
        if editor.frame != shown { editor.frame = shown }
        if editor.zoom != zoomScale { editor.zoom = zoomScale }
        let scale = traitCollection.displayScale
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        settle?.cancel()
        guard zoomScale > 1.01, shown.width > 0 else {
            editor.loupeChanged(pixels: pixels, visible: nil)
            return
        }
        // Only when the photo rests: while it moves, the last picture is drawn.
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, !Task.isCancelled, let part = geometry.part(of: self.shown) else { return }
            editor.loupeChanged(pixels: pixels, visible: part)
        }
    }

    /// `true`: draw every frame of an animation of the system's.
    private func follow(_ on: Bool) {
        isAnimating = on && isAnimating
        guard on != (link != nil) else { return }
        link?.invalidate()
        link = on ? CADisplayLink(target: self, selector: #selector(tick)) : nil
        link?.add(to: .main, forMode: .common)
    }
    @objc private func tick() { report() }

    /// Of the photo's own pixels, 1 is actual size.
    private var magnification: Double? {
        guard let map = editor.map, geometry.fitted.width > 0 else { return nil }
        return zoomScale / geometry.actualSize(native: map.nativeLongEdge(), displayScale: traitCollection.displayScale)
    }

    private func describe() {
        accessibilityValue = failure ?? magnification.map { $0.formatted(.percent.precision(.fractionLength(0))) }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { follow(true) }
    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centre()
        report()
        describe()
        if let magnification, isZooming || isAnimating { percent.show(magnification) }
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { report() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        isAnimating = false
        follow(false)
        report()
    }

    override func accessibilityZoomIn(at point: CGPoint) -> Bool { accessibilityZoom(by: 2) }
    override func accessibilityZoomOut(at point: CGPoint) -> Bool { accessibilityZoom(by: 0.5) }
    private func accessibilityZoom(by factor: Double) -> Bool {
        let zoom = (zoomScale * factor).clamped(to: 1...LoupeGeometry.maximumZoom)
        guard zoom != zoomScale else { return false }
        setZoomScale(zoom, animated: false)
        return true
    }

    /// 100 %, but never so little that nothing seems to happen.
    private var closeUp: CGFloat { geometry.closeUp(native: editor.map?.nativeLongEdge() ?? 0, displayScale: traitCollection.displayScale) }

    /// By keyboard, around the middle.
    private func zoom(_ step: ZoomStep) {
        let to: CGFloat = switch step {
        case .fit: 1
        case .full: closeUp
        case .toggle: zoomScale < 1.01 ? closeUp : 1
        case .closer: min(zoomScale * 1.5, maximumZoomScale)
        case .wider: max(zoomScale / 1.5, 1)
        }
        guard to != zoomScale else { return }
        follow(true)
        isAnimating = true
        setZoomScale(to, animated: true)
    }

    // MARK: Swiping and holding

    private var steps: [UIGestureRecognizer: Int] = [:]
    private let rest = UILongPressGestureRecognizer()

    /// Both are for the photo itself: a finger the tool in use has taken draws, and one on a photo zoomed in pans.
    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if steps[gesture] != nil { return !tool.isTracking && zoomScale < 1.01 }
        if gesture === rest { return !tool.isTracking && !isZooming }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    @objc private func swiped(_ swipe: UISwipeGestureRecognizer) { if let by = steps[swipe] { editor.step(by) } }

    @objc private func rested(_ rest: UILongPressGestureRecognizer) {
        switch rest.state {
        case .began: editor.holdsBefore = true
        case .ended, .cancelled, .failed: editor.holdsBefore = false
        default: break
        }
    }

    /// Three fingers with VoiceOver.
    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard zoomScale < 1.01, direction == .left || direction == .right else { return super.accessibilityScroll(direction) }
        return editor.step(direction == .left ? 1 : -1)
    }

    /// Between fitting and 100 %, around the finger.
    @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
        guard !tool.isEnabled || editor.grabs?(inLoupe(tap.location(in: self))) == false else { return }
        follow(true)
        isAnimating = true
        guard zoomScale < 1.01, let map = editor.map else { return setZoomScale(1, animated: true) }
        let scale = geometry.closeUp(native: map.nativeLongEdge(), displayScale: traitCollection.displayScale)
        let at = tap.location(in: picture)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        let p = hover.location(in: self)
        let on = hover.state == .began || hover.state == .changed
        if hover.zOffset > 0 { editor.pencil.showed(.hover) }
        editor.hover = on ? CGPoint(x: p.x - contentOffset.x, y: p.y - contentOffset.y) : nil
    }

    private func pass(_ phase: LoupeTouch.Phase, _ touch: UITouch, _ event: UIEvent?) {
        if touch.type == .pencil {
            // While it draws, the hand resting beside it does nothing.
            let isDown = phase == .began || phase == .moved
            if panGestureRecognizer.isEnabled == isDown { panGestureRecognizer.isEnabled = !isDown }
            if pinchGestureRecognizer?.isEnabled == isDown { pinchGestureRecognizer?.isEnabled = !isDown }
            pencil?.saw(touch)
        }
        let at = touch.preciseLocation(in: self)
        let predicted = event?.predictedTouches(for: touch) ?? []
        let seen = event?.coalescedTouches(for: touch) ?? [touch]
        editor.onTouch?(
            LoupeTouch(
                phase: phase, location: CGPoint(x: at.x - contentOffset.x, y: at.y - contentOffset.y),
                samples: seen.map(sample), predicted: predicted.map(sample), isPencil: touch.type == .pencil))
    }

    private func sample(_ touch: UITouch) -> LoupeTouch.Sample {
        let p = touch.preciseLocation(in: self)
        return LoupeTouch.Sample(touch, in: self, position: editor.onPicture(CGPoint(x: p.x - contentOffset.x, y: p.y - contentOffset.y)))
    }

    nonisolated deinit {}
}

extension LoupeTouch.Sample {
    init(_ touch: UITouch, in view: UIView, position: Position) {
        let pencil = touch.type == .pencil
        self.init(
            position: position, pressure: touch.pencilPressure, altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: view),
            roll: pencil ? PencilRoll.clockwise(touch.rollAngle) : 0, time: touch.timestamp,
            update: touch.estimatedPropertiesExpectingUpdates.contains(.force) ? touch.estimationUpdateIndex?.intValue : nil)
    }
}

extension UITouch {
    /// 0 to 1; `nil` for a finger.
    fileprivate var pencilPressure: Double? { type == .pencil && maximumPossibleForce > 0 ? Double(force / maximumPossibleForce) : nil }
}

/// The delegate of the tool's recognizer. Not the scroll view itself, which is the delegate of its own pan and pinch and has its
/// own answers for those.
private final class ToolRules: NSObject, UIGestureRecognizerDelegate {
    private let takes: (UITouch) -> Bool
    init(takes: @escaping (UITouch) -> Bool) { self.takes = takes }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { takes(touch) }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    nonisolated deinit {}
}

/// Says how large the photo is while it is zoomed, for a moment.
private final class ZoomBadge: UIVisualEffectView {
    private let label = UILabel()
    private var hiding: Task<Void, Never>?

    init() {
        super.init(effect: UIBlurEffect(style: .systemThinMaterialDark))
        label.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        contentView.addSubview(label)
        clipsToBounds = true
        isUserInteractionEnabled = false
        alpha = 0
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    func show(_ magnification: Double) {
        label.text = magnification.formatted(.percent.precision(.fractionLength(0)))
        label.sizeToFit()
        bounds.size = CGSize(width: label.bounds.width + 20, height: label.bounds.height + 10)
        label.center = CGPoint(x: bounds.midX, y: bounds.midY)
        layer.cornerRadius = bounds.height / 2
        alpha = 1
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { UIView.animate(withDuration: 0.25) { self?.alpha = 0 } }
        }
    }

    nonisolated deinit {}
}

/// Follows the first touch; a second finger means zooming, so it cancels.
final class ToolTouchRecognizer: UIGestureRecognizer {
    /// The Pencil's pressure arrives by radio, a little after its place.
    var onLatePressure: ((_ update: Int, _ pressure: Double) -> Void)?
    private let handler: (LoupeTouch.Phase, UITouch, UIEvent?) -> Void
    private var touch: UITouch?
    var isTracking: Bool { touch != nil }

    init(handler: @escaping (LoupeTouch.Phase, UITouch, UIEvent?) -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch {
            // (a resting palm must not stop the Pencil)
            guard touch.type != .pencil else { return touches.forEach { ignore($0, for: event) } }
            handler(.cancelled, touch, event)
            // The palm was down first: the Pencil takes over.
            if let pencil = touches.first(where: { $0.type == .pencil }) {
                self.touch = pencil
                handler(.began, pencil, event)
                return
            }
            self.touch = nil
            state = .cancelled
        } else if touches.count == 1, event.touches(for: self)?.count == 1, let first = touches.first {
            touch = first
            handler(.began, first, event)
            state = .began
        } else {
            state = .failed
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        handler(.moved, touch, event)
        state = .changed
    }

    override func touchesEstimatedPropertiesUpdated(_ touches: Set<UITouch>) {
        for touch in touches where !touch.estimatedProperties.contains(.force) {
            if let update = touch.estimationUpdateIndex?.intValue, let pressure = touch.pencilPressure { onLatePressure?(update, pressure) }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(.ended, touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(.cancelled, touches, event) }

    private func finish(_ phase: LoupeTouch.Phase, _ touches: Set<UITouch>, _ event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        handler(phase, touch, event)
        self.touch = nil
        state = phase == .ended ? .ended : .cancelled
    }

    override func reset() { touch = nil }

    nonisolated deinit {}
}
