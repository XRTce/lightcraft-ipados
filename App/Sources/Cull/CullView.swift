import LightCraftBridge
import SwiftUI

/// What a window culls.
struct CullStart: Identifiable {
    var photos: [UInt64]
    let id = UUID()
}

struct CullView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @State private var cull: CullModel
    @AppStorage("cull.advance") private var advance = true
    @AppStorage("cull.hint") private var showsHint = true
    @State private var hasKeys = false
    let onEdit: (UInt64) -> Void

    init(library: LibraryModel, photos: [UInt64], onEdit: @escaping (UInt64) -> Void) {
        _cull = State(initialValue: CullModel(library: library, photos: photos))
        self.onEdit = onEdit
    }

    var body: some View {
        NavigationStack {
            GeometryReader { window in
                VStack(spacing: 0) {
                    photos
                    bar(isCompact: window.size.width < 520)
                }
            }
            // (as shortcuts, or with SwiftUI's focus, an arrow now and then only moved the system's focus from button to button)
            .background {
                ArrowKeys(isOn: $hasKeys, leaves: false) { key, large in
                    if !large, key == .leftArrow || key == .rightArrow { cull.step(key == .rightArrow ? 1 : -1) }
                }
            }
            .background(Design.surround)
            .overlay { if showsHint { CullHint { showsHint = false; hasKeys = true } } }
            .overlay(alignment: .top) { NoticeView() }
            .background { keys }
            .background { LiveFollower(photo: cull.current) }
            .navigationTitle(title)
            // (beside the buttons three letters of it are left)
            .toolbar(removing: Device.isPhone ? .title : nil)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: library.state.selection.active) { cull.follow() }
        .onChange(of: library.photos) { cull.follow() }
        .onAppear {
            cull.start()
            router.cull = cull
            hasKeys = !showsHint
        }
        // (a menu or a sheet takes the keys: they come back when it is gone)
        .task(id: hasKeys) {
            while !hasKeys, !showsHint, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                if !Typing.shared.isActive { hasKeys = true }
            }
        }
        .onChange(of: showsHint) { if showsHint { hasKeys = false } }
        .onDisappear {
            router.cull = nil
            if cull.mode != .single { library.run(.select(cull.shown, active: cull.current)) }
        }
    }

    private var title: String {
        guard cull.mode == .single, let place = cull.place else { return cull.marks(of: cull.current) == nil ? "" : String(localized: "Compare") }
        return String(localized: "\(place + 1) of \(library.photos.count)")
    }

    private var photos: some View {
        GeometryReader { space in
            let shown = cull.shown
            let columns = CullPlan.columns(for: shown.count, width: space.size.width, height: space.size.height)
            let rows = (shown.count + columns - 1) / columns
            let size = CGSize(
                width: (space.size.width - CGFloat(columns - 1) * 4) / CGFloat(columns), height: (space.size.height - CGFloat(rows - 1) * 4) / CGFloat(rows))
            VStack(spacing: 4) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(shown.dropFirst(row * columns).prefix(columns), id: \.self) { id in
                            CullPhoto(cull: cull, photo: id, size: size, isAlone: shown.count == 1, onSwipe: swiped)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: size, initial: true) { cull.pixels = CGSize(width: size.width * scale, height: size.height * scale) }
        }
    }

    @Environment(\.displayScale) private var scale

    /// Next photo after a choice, in single view only: side by side the others are still to be judged.
    private var stepsOn: Bool { advance && cull.mode == .single }

    private func swiped(_ swipe: CullSwipe) {
        if let call = swipe.call(cull.mode == .single ? nil : [cull.current], advance: stepsOn) { library.run(call) }
    }

    @ViewBuilder
    private func bar(isCompact: Bool) -> some View {
        if let marks = cull.marks(of: cull.current) {
            HStack {
                CullBar(photo: marks, advance: stepsOn, isCompact: isCompact)
                if case .compare = cull.mode {
                    Button("Keep This One", systemImage: "arrow.left.square") { cull.keepCandidate() }
                        .labelStyle(.iconOnly)
                        .frame(width: Design.row, height: Design.row)
                        .help("Compare the next photo with the one on the right")
                        .accessibilityIdentifier("cull-keep")
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Design.panel)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("cull-done")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Undo", systemImage: "arrow.uturn.backward") { library.run(.undo) }
                .disabled(library.history.undo == nil)
            if cull.mode == .single {
                Button("Compare", systemImage: "rectangle.split.2x1") { cull.compare() }
                    .keyboardShortcut("c", modifiers: [])
                    .disabled(library.photos.count < 2)
                    .accessibilityIdentifier("cull-compare")
            } else {
                Button("Single Photo", systemImage: "rectangle") { cull.single(cull.current) }
                    .keyboardShortcut("e", modifiers: [])
                    .accessibilityIdentifier("cull-single")
            }
            Button("Edit", systemImage: "slider.horizontal.3") {
                let photo = cull.current
                cull.single(photo)
                dismiss()
                onEdit(photo)
            }
            Menu("More", systemImage: "ellipsis") {
                Toggle("Go to Next Photo Automatically", isOn: $advance)
                Button("Gestures and Keys", systemImage: "questionmark.circle") { showsHint = true }
            }
        }
    }

    private var keys: some View {
        // (flags, stars and labels are in the menu bar)
        ZStack {
            Button("Previous Photo") { cull.step(-1) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Photo") { cull.step(1) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("Zoom") { toggleZoom() }.keyboardShortcut("z", modifiers: [])
            Button("Next Photo") { cull.step(1) }.keyboardShortcut(.space, modifiers: [])
        }
        .invisibleKeys()
    }

    private func toggleZoom() {
        withAnimation(.snappy) { cull.zoom = cull.zoom.isZoomed ? LinkedZoom() : LinkedZoom(scale: max(2, cull.fullScale(cull.current))) }
    }
}

private struct CullPhoto: View {
    let cull: CullModel
    let photo: UInt64
    let size: CGSize
    let isAlone: Bool
    let onSwipe: (CullSwipe) -> Void
    @AppStorage(CullSwipe.upKey) private var up = CullSwipe.pick
    @AppStorage(CullSwipe.downKey) private var down = CullSwipe.reject
    @State private var pinched: Double?
    @State private var panned = CGSize.zero
    /// A swipe on the single photo, before it is decided.
    @State private var swipe = CGSize.zero

    private var image: UIImage? { cull.pictures[photo].map { UIImage(cgImage: $0.image) } ?? Thumbnails.shared.last(photo) }

    var body: some View {
        let image = image
        let aspect = image.map { $0.size.width / max($0.size.height, 1) } ?? 1.5
        let fitted = LinkedZoom.fitted(aspect: aspect, in: size)
        let frame = cull.zoom.frame(fitted: fitted, in: size)
        ZStack(alignment: .topLeading) {
            Color.clear
            if let image {
                Image(uiImage: image).resizable().frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                if cull.zoom.isZoomed, let detail = cull.pictures[photo]?.detail {
                    Image(uiImage: UIImage(cgImage: detail.image)).resizable()
                        .frame(width: detail.part.width * frame.width, height: detail.part.height * frame.height)
                        .offset(x: frame.minX + detail.part.x * frame.width, y: frame.minY + detail.part.y * frame.height)
                }
            } else if cull.failures[photo] == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let failure = cull.failures[photo] {
                ContentUnavailableView("The Photo Can't Be Shown", systemImage: "exclamationmark.triangle", description: Text(failure))
            }
        }
        .frame(width: max(size.width, 0), height: max(size.height, 0))
        .offset(isAlone ? CGSize(width: swipe.width, height: swipe.height) : .zero)
        .clipped()
        .overlay(alignment: .topTrailing) { if !isAlone { corner } }
        .overlay { if !isAlone, cull.current == photo { Rectangle().strokeBorder(Color.accentColor, lineWidth: 3).allowsHitTesting(false) } }
        .overlay { if isAlone { verdict } }
        .contentShape(.rect)
        .onChange(of: cull.pictures[photo] != nil, initial: true) { _, isShown in if isShown { cull.appeared(photo) } }
        .gesture(magnify)
        .simultaneousGesture(drag(fitted))
        .gesture(SpatialTapGesture(count: 2).onEnded { toggleZoom(at: $0.location, frame) }.exclusively(before: TapGesture().onEnded { cull.focus(photo) }))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cull.library.photos.first { $0.id == photo }?.name ?? "")
        .accessibilityValue(value)
        .accessibilityAddTraits(cull.current == photo ? [.isImage, .isSelected] : .isImage)
        .accessibilityAction { cull.focus(photo) }
        .accessibilityAction(named: "Next Photo") { cull.step(1) }
        .accessibilityAction(named: "Previous Photo") { cull.step(-1) }
        .accessibilityIdentifier("cull-photo")
    }

    private var value: String {
        guard let marks = cull.marks(of: photo) else { return "" }
        let flag = marks.flag == "pick" ? String(localized: "Pick") : marks.flag == "reject" ? String(localized: "Reject") : String(localized: "No Flag")
        return String(localized: "\(flag), \(marks.rating) stars")
    }

    @ViewBuilder
    private var corner: some View {
        let isSurvey = if case .survey = cull.mode { true } else { false }
        if let marks = cull.marks(of: photo), isSurvey || marks.flag != "none" || marks.rating > 0 {
            HStack(spacing: 4) {
                if marks.flag != "none" {
                    Image(systemName: marks.flag == "pick" ? "flag.fill" : "flag.slash.fill").foregroundStyle(marks.flag == "pick" ? Color.white : .red)
                }
                if marks.rating > 0 { Text(String(repeating: "★", count: marks.rating)) }
                if isSurvey {
                    Button("Take Away", systemImage: "xmark") { cull.remove(photo) }
                        .labelStyle(.iconOnly)
                        .frame(width: Design.row, height: Design.row)
                        .contentShape(.rect)
                }
            }
            .font(.footnote)
            .padding(.leading, 10)
            .padding(.trailing, isSurvey ? 0 : 10)
            .frame(minHeight: 28)
            .background(.black.opacity(0.5), in: .capsule)
            .padding(6)
        }
    }

    /// What letting go will do.
    @ViewBuilder
    private var verdict: some View {
        if let choice = decided(swipe) {
            Label { Text(choice.title) } icon: { Image(systemName: choice.symbol) }
                .font(.title2.bold())
                .padding()
                .background(.thinMaterial, in: .capsule)
                .foregroundStyle(choice == .reject ? Color.red : .primary)
        }
    }

    private func decided(_ d: CGSize) -> CullSwipe? {
        guard abs(d.height) > 80, abs(d.height) > abs(d.width) * 1.5 else { return nil }
        let choice = d.height < 0 ? up : down
        return choice == .nothing ? nil : choice
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .onChanged {
                let start = pinched ?? cull.zoom.scale
                pinched = start
                cull.zoom.scale = (start * $0.magnification).clamped(to: 1...16)
            }
            .onEnded { _ in
                pinched = nil
                if !cull.zoom.isZoomed { withAnimation(.snappy) { cull.zoom = LinkedZoom() } }
            }
    }

    private func drag(_ fitted: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged {
                if cull.zoom.isZoomed {
                    let step = CGSize(width: $0.translation.width - panned.width, height: $0.translation.height - panned.height)
                    panned = $0.translation
                    cull.zoom = cull.zoom.moved(by: step, fitted: fitted, in: size)
                } else if pinched == nil {
                    swipe = $0.translation
                }
            }
            .onEnded { drag in
                panned = .zero
                let (d, wasSwipe) = (swipe, swipe != .zero)
                withAnimation(.snappy) { swipe = .zero }
                guard wasSwipe, !cull.zoom.isZoomed else { return }
                if isAlone, let choice = decided(d) {
                    onSwipe(choice)
                } else if abs(drag.predictedEndTranslation.width) > 120, abs(d.width) > abs(d.height) {
                    cull.step(d.width < 0 ? 1 : -1)
                }
            }
    }

    private func toggleZoom(at point: CGPoint, _ frame: CGRect) {
        cull.focus(photo)
        withAnimation(.snappy) {
            guard !cull.zoom.isZoomed, frame.width > 0, frame.height > 0 else { return cull.zoom = LinkedZoom() }
            cull.zoom = LinkedZoom(
                scale: max(2, cull.fullScale(photo)), x: ((point.x - frame.minX) / frame.width).clamped(to: 0...1),
                y: ((point.y - frame.minY) / frame.height).clamped(to: 0...1))
        }
    }
}

/// Shown once, and again from the menu.
private struct CullHint: View {
    let onClose: () -> Void
    @AppStorage(CullSwipe.upKey) private var up = CullSwipe.pick
    @AppStorage(CullSwipe.downKey) private var down = CullSwipe.reject

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Go Through Your Photos").font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            row("arrow.left.and.right", "Swipe left or right for the next photo", "← →")
            if up != .nothing { row("arrow.up", "Swipe up: \(String(localized: up.title))", up == .pick ? "P" : "") }
            if down != .nothing { row("arrow.down", "Swipe down: \(String(localized: down.title))", down == .reject ? "X" : "") }
            row("star", "Tap the stars, or press a number", "0–5")
            row("circle.hexagongrid", "Color labels", "6–9")
            row("plus.magnifyingglass", "Double-tap to see the full size", "Z")
            row("rectangle.split.2x1", "Compare two photos", "C")
            Button("Start", action: onClose)
                .buttonStyle(.glassProminent).foregroundStyle(Design.onAccent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("cull-hint-close")
        }
        .padding(24)
        .frame(maxWidth: 440)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func row(_ symbol: String, _ text: LocalizedStringKey, _ keys: String) -> some View {
        HStack {
            Image(systemName: symbol).frame(width: 32)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            if !Device.isPhone { Text(verbatim: keys).font(.callout.monospaced()).foregroundStyle(.primary) }
        }
    }
}
