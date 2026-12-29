import LightCraftBridge
import SwiftUI
import UIKit

/// Photos over the whole screen, one after the other, as the engine composes slides.
struct SlideshowView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var order: SlideOrder
    @State private var playback = SlideshowPlayback()
    @State private var titles = SlideshowTitles()
    /// The settings are here: before that nothing is shown, or the show would begin without its title.
    @State private var isReady = false
    @State private var isPlaying = true
    @State private var showsControls = true
    @State private var showsSettings = false
    /// A title screen looked at in the settings.
    @State private var preview: SlideOrder.Item?
    @State private var slide: Slide?
    /// Made ahead of time.
    @State private var next: Slide?
    @State private var clock = SlideClock()
    /// Between slides that fade through a color.
    @State private var veil = 0.0
    @State private var problem: String?
    @State private var size = CGSize.zero
    /// Another style: all slides look different.
    @State private var look = 0
    /// Another way for pan and zoom each time.
    @State private var seed = UInt64.random(in: 0 ... .max)
    @FocusState private var focused: Bool

    private struct Slide: Equatable {
        let item: SlideOrder.Item
        let look: Int
        let size: CGSize
        let image: CGImage
        let moving: CGRect
    }
    private struct Shown: Equatable { let item: SlideOrder.Item?; let look: Int; let size: CGSize; let isReady: Bool }
    private struct Clock: Equatable { let shown: SlideOrder.Item?; let runs: Bool; let seconds: Double }

    init(photos: [UInt64]) { _order = State(initialValue: SlideOrder(photos)) }

    private var item: SlideOrder.Item? { preview ?? order.item }
    private var runs: Bool { isPlaying && !playback.manual && !showsSettings }

    var body: some View {
        ZStack {
            Color.black
            if let slide {
                picture(slide).id(slide.item).transition(.opacity)
            } else if problem == nil {
                ProgressView().tint(.white)
            }
            if let problem { ContentUnavailableView("This Slide Can't Be Shown", systemImage: "exclamationmark.triangle", description: Text(problem)) }
            Color(cgColor: hexColor(playback.fadeColor ?? "#000000")).opacity(veil).allowsHitTesting(false)
        }
        .ignoresSafeArea()
        .contentShape(.rect)
        .onTapGesture { withAnimation { showsControls.toggle() } }
        .gesture(DragGesture(minimumDistance: 40).onEnded { step($0.translation.width < 0 ? 1 : -1) })
        .overlay(alignment: .bottom) { if showsControls { controls.padding(.bottom, 32) } }
        // (without the safe area: the slides cover the screen)
        .background { Color.black.ignoresSafeArea().onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 } }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(.hidden)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) { isPlaying.toggle(); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .task {
            focused = true
            await readSettings()
            if playback.randomOrder { order.shuffle(true) }
            if titles.intro.enabled { order.showIntro() }
            isReady = true
        }
        .task(id: Shown(item: item, look: look, size: size, isReady: isReady)) { await show() }
        .task(id: Clock(shown: slide?.item, runs: runs, seconds: duration(slide?.item))) { await wait() }
        .onChange(of: runs) { clock.run(runs) }
        .onChange(of: playback.repeat) { order.hasEnding = titles.ending.enabled && !playback.repeat }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = BackgroundWork.running > 0 }
    }

    private func readSettings() async {
        playback = await library.ask(.slideshowPlayback()) ?? playback
        titles = await library.ask(.slideshowStyle("titles")) ?? titles
        order.hasEnding = titles.ending.enabled && !playback.repeat
    }

    private func picture(_ slide: Slide) -> some View {
        SlidePicture(image: slide.image, moving: slide.moving, motion: motion(of: slide.item), clock: clock, seconds: duration(slide.item), runs: runs)
            .accessibilityElement()
            .accessibilityLabel(name(slide.item))
            .accessibilityIdentifier("slide")
    }

    private func name(_ item: SlideOrder.Item) -> String {
        switch item {
        case .intro: String(localized: "Intro Screen")
        case .ending: String(localized: "Ending Screen")
        case .photo(let id): library.photos.first { $0.id == id }?.name ?? ""
        }
    }

    private func motion(of item: SlideOrder.Item) -> SlideMotion? {
        guard playback.panAndZoom, !playback.manual, !reduceMotion, case .photo(let id) = item else { return nil }
        return slideMotion(key: seed &+ id &* 0x9e37_79b9_7f4a_7c15, amount: playback.panAndZoomAmount)
    }

    // MARK: Playing

    private func duration(_ item: SlideOrder.Item?) -> Double {
        switch item {
        case .intro: titles.intro.duration ?? playback.slideDuration
        case .ending: titles.ending.duration ?? playback.slideDuration
        default: playback.slideDuration
        }
    }

    private func step(_ steps: Int) {
        // (from hand, a show that does not repeat stays at its last slide)
        _ = order.move(steps, repeats: playback.repeat)
    }

    private func wait() async {
        guard let slide, runs else { return }
        // (after a pause, the rest of its time)
        try? await Task.sleep(for: .seconds(max(0, duration(slide.item) - clock.seconds(at: .now))))
        guard !Task.isCancelled else { return }
        if !order.move(1, repeats: playback.repeat) { withAnimation { (isPlaying, showsControls) = (false, true) } }
    }

    private func show() async {
        guard isReady, let item, size.width > 0 else { return }
        do {
            let new = if let next, next.item == item, next.look == look, next.size == size { next } else { try await make(item) }
            guard !Task.isCancelled else { return }
            problem = nil
            await change(to: new)
        } catch {
            guard !Task.isCancelled else { return }
            // (one that fails does not end the show)
            (slide, problem) = (nil, text(of: error))
            if isPlaying, order.photos.count > 1 {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { step(1) }
            }
            return
        }
        if preview == nil, let following = order.item(1, repeats: playback.repeat), following != item, let made = try? await make(following), !Task.isCancelled {
            next = made
        }
    }

    private func change(to new: Slide) async {
        let isSame = slide?.item == new.item
        let fades = slide != nil && !isSame && !reduceMotion && playback.fadeDuration > 0
        func begin() {
            slide = new
            guard !isSame else { return }
            clock = SlideClock()
            clock.run(runs)
        }
        guard fades else {
            veil = 0
            return begin()
        }
        guard playback.fadeColor != nil else {
            veil = 0
            return withAnimation(.easeInOut(duration: playback.fadeDuration)) { begin() }
        }
        withAnimation(.linear(duration: playback.fadeDuration / 2)) { veil = 1 }
        try? await Task.sleep(for: .seconds(playback.fadeDuration / 2))
        // (another slide was asked for meanwhile: it lifts the veil)
        guard !Task.isCancelled else { return }
        begin()
        withAnimation(.linear(duration: playback.fadeDuration / 2)) { veil = 0 }
    }

    private func make(_ item: SlideOrder.Item) async throws -> Slide {
        guard let engine = library.engine else { throw CancellationError() }
        let (size, look, width, height) = (size, look, Int(size.width * scale), Int(size.height * scale))
        switch item {
        case .photo(let photo):
            let (image, moving) = try await engine.slide(photo, width: width, height: height)
            return Slide(item: item, look: look, size: size, image: image, moving: CGRect(x: moving.x, y: moving.y, width: moving.width, height: moving.height))
        case .intro, .ending:
            let image = try await engine.slideTitle(ending: item == .ending, width: width, height: height)
            return Slide(item: item, look: look, size: size, image: image, moving: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 8) {
            button("Close", "xmark") { dismiss() }.accessibilityIdentifier("slideshow-close")
            button("Previous", "backward.fill") { step(-1) }
            button(isPlaying ? "Pause" : "Play", isPlaying ? "pause.fill" : "play.fill") { isPlaying.toggle() }
            button("Next", "forward.fill") { step(1) }
            button("Settings", "slider.horizontal.3") { showsSettings = true }
                .accessibilityIdentifier("slideshow-settings")
                .popover(isPresented: $showsSettings) {
                    SlideshowSettings(playback: $playback, photo: order.current, photos: order.photos, preview: $preview) {
                        look += 1
                        Task { await readSettings() }
                    }
                    .frame(idealWidth: 380, idealHeight: 600)
                    // (opaque: the photo behind made the headings hard to read)
                    .presentationBackground(Color(.systemGroupedBackground))
                    .onDisappear { preview = nil }
                }
        }
        .padding(8)
        // (dark, so the white symbols stay readable on a bright photo)
        .glassEffect(.regular.tint(.black.opacity(0.5)), in: .capsule)
        .onChange(of: playback.randomOrder) { order.shuffle(playback.randomOrder) }
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action).labelStyle(.iconOnly).foregroundStyle(.white)
            .frame(width: Design.row, height: Design.row).contentShape(.rect).hoverEffect()
    }
}

/// A slide of the screen's size. With a `motion`, the photo on it moves slowly from one window of itself to another.
private struct SlidePicture: View {
    let image: CGImage
    /// The photo on the slide, 0 to 1.
    let moving: CGRect
    let motion: SlideMotion?
    let clock: SlideClock
    let seconds: Double
    let runs: Bool

    var body: some View {
        GeometryReader { space in
            Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: space.size.width, height: space.size.height)
            if let motion, let photo = cut {
                TimelineView(.animation(paused: !runs)) { now in
                    let window = window(motion, seconds > 0 ? (clock.seconds(at: now.date) / seconds).clamped(to: 0...1) : 1)
                    let place = CGSize(width: moving.width * space.size.width, height: moving.height * space.size.height)
                    Image(decorative: photo, scale: 1).resizable()
                        .frame(width: place.width / window.width, height: place.height / window.height)
                        .offset(x: -window.minX / window.width * place.width, y: -window.minY / window.height * place.height)
                        .frame(width: place.width, height: place.height, alignment: .topLeading)
                        .clipped()
                        .offset(x: moving.minX * space.size.width, y: moving.minY * space.size.height)
                }
            }
        }
    }

    private var cut: CGImage? {
        let (w, h) = (Double(image.width), Double(image.height))
        return image.cropping(to: CGRect(x: moving.minX * w, y: moving.minY * h, width: moving.width * w, height: moving.height * h).integral)
    }

    private func window(_ motion: SlideMotion, _ part: Double) -> CGRect {
        func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * part }
        let (a, b) = (motion.start, motion.end)
        return CGRect(x: between(a.x, b.x), y: between(a.y, b.y), width: between(a.width, b.width), height: between(a.height, b.height))
    }
}
