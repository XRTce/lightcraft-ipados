import LightCraftBridge
import SwiftUI
import UIKit

/// The photos of the library as a grid.
struct PhotoGrid: UIViewControllerRepresentable {
    /// What the grid shows; read from the model once per change, never by the cells.
    struct Contents {
        var engine: Engine?
        var photos: [GridPhoto]
        var groups: [PhotoGroup]
        var selection: LibraryState.Selection
        /// Another source starts at its top.
        var source: PhotoSource?
        var version: (UInt64) -> Int
        var missing: Set<UInt64>
        /// Of the missing ones those with a smart preview.
        var standIns: Set<UInt64> = []
        /// Those with something to tell; the others are where they belong.
        var sync: [UInt64: String] = [:]
        /// The album whose photos can be put in order by dragging.
        var orderedAlbum: UInt64?
        var style: GridStyle
        var size: Double
        var isSelecting: Bool
        /// Heights of the bars over its top and bottom.
        var bars = Bars()

        struct Bars: Equatable { var top = 0.0; var bottom = 0.0 }
    }

    let library: LibraryModel
    let contents: Contents
    let positions: GridPositions
    let onSelecting: (Bool) -> Void
    let onSize: (Double) -> Void
    let onOpen: (GridPlace) -> Void
    /// The editor covers the grid.
    let onCovered: () -> Void
    /// The menu for these photos; `nil` for the engine's selection.
    let menu: ([UInt64]?, UInt64) -> [PhotoActionSection]
    let perform: (PhotoAction.Effect) -> Void

    func makeUIViewController(context: Context) -> PhotoGridController { PhotoGridController(library: library) }
    func updateUIViewController(_ controller: PhotoGridController, context: Context) { controller.update(self) }
}

/// Where the grid was in each source, for the way back to it.
final class GridPositions {
    /// The first photo in view, its place, and how far its top is from the top of the view.
    struct Position { let photo: UInt64, place: Int, y: Double }
    var last: [PhotoSource: Position] = [:]

    nonisolated deinit {}
}

final class PhotoGridController: UICollectionViewController, UICollectionViewDataSourcePrefetching, UICollectionViewDragDelegate,
    UICollectionViewDropDelegate, UIGestureRecognizerDelegate {
    private let library: LibraryModel
    private let layout = PhotoLayout()
    private var grid: PhotoGrid?
    private var places: [UInt64: Int] = [:]
    private var ids: [UInt64] = []
    private var titles: [String] = []
    private var sectionSizes: [Int] = []
    private var source: UICollectionViewDiffableDataSource<String, UInt64>?
    private var prefetches: [UInt64: Task<Void, Never>] = [:]

    init(library: LibraryModel) {
        self.library = library
        super.init(collectionViewLayout: layout)
        clearsSelectionOnViewWillAppear = false
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not in a storyboard") }

    override func viewDidLoad() {
        super.viewDidLoad()
        collectionView.backgroundColor = .systemBackground
        collectionView.alwaysBounceVertical = true
        collectionView.allowsMultipleSelectionDuringEditing = true
        collectionView.allowsFocus = true
        collectionView.remembersLastFocusedIndexPath = true
        collectionView.prefetchDataSource = self
        collectionView.dragDelegate = self
        collectionView.dropDelegate = self
        collectionView.dragInteractionEnabled = true
        collectionView.accessibilityIdentifier = "photo-grid"
        // (its headers grow with the text)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (grid: PhotoGridController, _) in grid.layout.invalidateLayout() }
        let pinchGesture = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinchGesture.delegate = self
        collectionView.addGestureRecognizer(pinchGesture)
        let hold = HoldGesture()
        hold.cancelsTouchesInView = false
        hold.delegate = self
        hold.onHold = { [weak self] in self?.startsHold() ?? false }
        hold.onSideways = { [weak self] in self?.startsSideways() ?? false }
        hold.onMove = { [weak self] in self?.holdMoved() }
        hold.onEnd = { [weak self] in self?.holdEnded() }
        collectionView.addGestureRecognizer(hold)
        self.hold = hold

        let cell = UICollectionView.CellRegistration<PhotoCell, UInt64> { [weak self] cell, _, id in self?.fill(cell, with: id) }
        let header = UICollectionView.SupplementaryRegistration<PhotoHeader>(elementKind: PhotoLayout.header) { [weak self] view, _, path in
            self?.fill(view, section: path.section)
        }
        let source = UICollectionViewDiffableDataSource<String, UInt64>(collectionView: collectionView) { view, path, id in
            view.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        source.supplementaryViewProvider = { view, _, path in view.dequeueConfiguredReusableSupplementary(using: header, for: path) }
        self.source = source
    }

    // MARK: What it shows

    func update(_ grid: PhotoGrid) {
        loadViewIfNeeded()
        let before = self.grid?.contents
        self.grid = grid
        let contents = grid.contents

        layout.style = contents.style
        if collectionView.contentInset.top != contents.bars.top || collectionView.contentInset.bottom != contents.bars.bottom {
            collectionView.contentInset = UIEdgeInsets(top: contents.bars.top, left: 0, bottom: contents.bars.bottom, right: 0)
            collectionView.verticalScrollIndicatorInsets = collectionView.contentInset
        }
        if !isPinching { layout.size = contents.size }
        if collectionView.isEditing != contents.isSelecting { collectionView.isEditing = contents.isSelecting }

        if let before, before.source != contents.source { keepPosition(in: before.source) }
        let ids = contents.photos.map(\.id)
        stackTones = [:]
        for photo in contents.photos { if let stack = photo.stack, stack.open, stackTones[stack.id] == nil { stackTones[stack.id] = stackTones.count } }
        let sections = Self.sections(contents.groups, photos: ids.count)
        if ids != self.ids || sections.titles != titles || sections.sizes != sectionSizes {
            show(ids, sections, contents)
        }
        if before?.source != contents.source {
            scrollToTop()
            returning = contents.source.flatMap { grid.positions.last[$0] }
            view.setNeedsLayout()
        }
        for path in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: path) as? PhotoCell, let id = source?.itemIdentifier(for: path) else { continue }
            fill(cell, with: id)
        }
        for path in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: PhotoLayout.header) {
            guard let view = collectionView.supplementaryView(forElementKind: PhotoLayout.header, at: path) as? PhotoHeader else { continue }
            fill(view, section: path.section)
        }
        showSelection(contents.selection)
    }

    /// Headers and the number of photos below each. Every photo is in one, whatever the headers say.
    private static func sections(_ groups: [PhotoGroup], photos: Int) -> (titles: [String], sizes: [Int]) {
        var titles: [String] = [], sizes: [Int] = []
        var left = photos
        for group in groups where group.count > 0 && left > 0 {
            titles.append(group.label)
            sizes.append(min(group.count, left))
            left -= min(group.count, left)
        }
        if sizes.isEmpty { return ([], photos == 0 ? [] : [photos]) }
        sizes[sizes.count - 1] += left
        return (titles, sizes)
    }

    private func show(_ ids: [UInt64], _ sections: (titles: [String], sizes: [Int]), _ contents: PhotoGrid.Contents) {
        let old = self.ids.count
        self.ids = ids
        (titles, sectionSizes) = sections
        places = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        layout.hasHeaders = !titles.isEmpty
        layout.counts = sectionSizes
        layout.aspects = contents.photos.map(aspect)

        var snapshot = NSDiffableDataSourceSnapshot<String, UInt64>()
        var first = 0
        var names = Set<String>()
        for (index, size) in sectionSizes.enumerated() {
            var name = titles.indices.contains(index) ? titles[index] : ""
            while !names.insert(name).inserted { name += " " }
            snapshot.appendSections([name])
            snapshot.appendItems(Array(ids[first..<first + size]), toSection: name)
            first += size
        }
        // (a diff that moves thousands of cells is slower than showing them anew, and says nothing)
        if old > 0, view.window != nil, abs(old - ids.count) <= 200 {
            source?.apply(snapshot, animatingDifferences: !UIAccessibility.isReduceMotionEnabled)
        } else {
            source?.applySnapshotUsingReloadData(snapshot)
        }
        restartSweep()
    }

    private func aspect(_ photo: GridPhoto) -> Double {
        Thumbnails.shared.aspects[photo.id] ?? (photo.width > 0 && photo.height > 0 ? Double(photo.width) / Double(photo.height) : 1.5)
    }

    private func photo(_ id: UInt64) -> GridPhoto? {
        guard let place = places[id], let photos = grid?.contents.photos, photos.indices.contains(place) else { return nil }
        return photos[place]
    }

    /// Numbers the open stacks in view, so that neighbours get different colours.
    private var stackTones: [UInt64: Int] = [:]

    private func stackMark(_ photo: GridPhoto) -> PhotoCell.StackMark? {
        guard let stack = photo.stack, let photos = grid?.contents.photos, let place = places[photo.id] else { return nil }
        func isSame(_ i: Int) -> Bool { photos.indices.contains(i) && photos[i].stack?.id == stack.id }
        return PhotoCell.StackMark(
            position: Int(stack.position), count: Int(stack.count), tone: stack.open ? stackTones[stack.id] : nil, goesOn: isSame(place + 1), cameBefore: isSame(place - 1))
    }

    private func fill(_ cell: PhotoCell, with id: UInt64) {
        guard let contents = grid?.contents, let photo = photo(id) else { return }
        cell.show(
            PhotoCell.Contents(
                photo: photo, version: contents.version(id), stack: stackMark(photo), isMissing: contents.missing.contains(id),
                hasStandIn: contents.standIns.contains(id), sync: contents.sync[id],
                isSelecting: contents.isSelecting),
            pixels: pixels, engine: contents.engine, onStack: { [weak self] in self?.library.run(.toggleStack([$0])) })
    }

    private func fill(_ header: PhotoHeader, section: Int) {
        guard titles.indices.contains(section) else { return }
        header.show(titles[section], isSelecting: grid?.contents.isSelecting == true) { [weak self] in self?.selectAll(in: section) }
    }

    /// Of a photo's long side on screen.
    private var pixels: CGFloat { layout.size * (layout.style == .square ? 1 : 1.4) * traitCollection.displayScale }

    override func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PhotoCell)?.stop()
    }

    override func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        // (a prepared cell may have been stopped before it came on screen)
        if let cell = cell as? PhotoCell, let id = source?.itemIdentifier(for: indexPath) { fill(cell, with: id) }
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let contents = grid?.contents, let engine = contents.engine else { return }
        let edge = Thumbnails.edge(for: pixels)
        for id in indexPaths.compactMap({ source?.itemIdentifier(for: $0) }) where prefetches[id] == nil {
            let version = contents.version(id)
            prefetches[id] = Task { [weak self] in
                _ = try? await Thumbnails.shared.load(id, version: version, edge: edge, from: engine)
                self?.prefetches[id] = nil
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for id in indexPaths.compactMap({ source?.itemIdentifier(for: $0) }) { prefetches[id]?.cancel() }
    }

    // MARK: Scrolling and size

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        revealActive()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        leaveTwoFingersToThePinch()
        setNeedsFocusUpdate()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        keepPosition(in: grid?.contents.source)
        endSweep()
        grid?.onCovered()
        rest()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        returnToPosition()
        guard let item = layout.photoToKeep else { return }
        layout.photoToKeep = nil
        if let path = layout.path(of: item) { collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false) }
    }

    /// Where this source was left. For a moment longer than it takes to go there: the sidebar and the bars still change the
    /// grid's size then.
    private var returning: GridPositions.Position?
    private var arriving: Task<Void, Never>?

    private func returnToPosition() {
        guard let position = returning, !ids.isEmpty, collectionView.bounds.height > 0 else { return }
        layout.prepare()
        // (without the photo, those that are there now where it was)
        let place = places[position.photo] ?? min(position.place, ids.count - 1)
        guard layout.geometry.frames.indices.contains(place) else { return }
        if arriving == nil {
            arriving = Task {
                try? await Task.sleep(for: .seconds(1))
                (returning, arriving) = (nil, nil)
            }
        }
        let inset = collectionView.adjustedContentInset
        let end = max(-inset.top, layout.geometry.height + inset.bottom - collectionView.bounds.height)
        collectionView.contentOffset.y = (layout.geometry.frames[place].minY - position.y).clamped(to: -inset.top...end)
    }

    private func keepPosition(in source: PhotoSource?) {
        // (one that was not reached yet stays)
        guard let source, let grid, returning == nil, !ids.isEmpty, collectionView.bounds.height > 0 else { return }
        let top = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
        let first = layout.geometry.items(from: top, to: collectionView.bounds.maxY).first
        guard top > 1, let first, ids.indices.contains(first) else { grid.positions.last[source] = nil; return }
        grid.positions.last[source] = .init(photo: ids[first], place: first, y: layout.geometry.frames[first].minY - collectionView.contentOffset.y)
    }

    private func scrollToTop() {
        collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: false)
    }

    /// Back from the editor, or after a key moved on: the photo in question is on screen.
    private func revealActive() {
        guard returning == nil, let active = grid?.contents.selection.active, let place = places[active], layout.geometry.frames.indices.contains(place) else { return }
        let seen = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        let frame = layout.geometry.frames[place]
        guard frame.minY < seen.minY || frame.maxY > seen.maxY, let path = layout.path(of: place) else { return }
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
    }

    private var inset = 0.0

    /// A bar over the grid came or went: a grid at its top stays there, so that nothing lies under the bar, and the date that
    /// sticks to the top moves with it.
    override func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
        let (old, new) = (inset, scrollView.adjustedContentInset.top)
        guard new != old else { return }
        inset = new
        if scrollView.contentOffset.y <= -old + 1 { scrollView.contentOffset.y = -new }
        layout.invalidateLayout(with: layout.invalidationContext(forBoundsChange: scrollView.bounds))
    }

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        library.pace = .pause
        returning = nil
    }
    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { rest() } }
    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { rest() }

    /// Turned and cropped photos show their real shape once they have been rendered; the grid makes room when it rests.
    private func rest() {
        library.pace = .normal
        guard layout.style == .justified, let photos = grid?.contents.photos, photos.count == layout.aspects.count else { return }
        let aspects = photos.map(aspect)
        guard zip(aspects, layout.aspects).contains(where: { abs($0 - $1) > 0.03 * $1 }) else { return }
        let middle = layout.geometry.items(from: collectionView.bounds.midY, to: collectionView.bounds.midY).first
        layout.aspects = aspects
        layout.photoToKeep = middle
        layout.invalidateLayout()
    }

    /// The system lets two fingers choose photos, and takes a pinch for that before the pinch has begun, without asking.
    private func leaveTwoFingersToThePinch() {
        for case let pan as UIPanGestureRecognizer in collectionView.gestureRecognizers ?? []
        where pan !== collectionView.panGestureRecognizer && pan.minimumNumberOfTouches > 1 { pan.isEnabled = false }
    }

    private var isPinching = false
    private var pinch: (size: Double, item: Int, y: CGFloat)?

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        let at = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            isPinching = true
            collectionView.panGestureRecognizer.isEnabled = false
            let row = layout.geometry.items(from: at.y, to: at.y)
            let item = row.first { layout.geometry.frames[$0].maxX >= at.x } ?? row.first ?? 0
            pinch = (layout.size, item, at.y - collectionView.contentOffset.y)
        case .changed:
            guard let pinch, layout.geometry.frames.indices.contains(pinch.item) else { return }
            let before = layout.geometry.frames[pinch.item].height
            layout.size = (pinch.size * gesture.scale).clamped(to: GridGeometry.sizes)
            layout.prepare()
            let frame = layout.geometry.frames[pinch.item]
            guard frame.height != before else { return }
            // The photo between the fingers stays there.
            let change = {
                let inset = self.collectionView.adjustedContentInset
                let end = max(-inset.top, self.layout.geometry.height + inset.bottom - self.collectionView.bounds.height)
                self.collectionView.contentOffset.y = (frame.midY - pinch.y).clamped(to: -inset.top...end)
                self.collectionView.layoutIfNeeded()
            }
            if layout.style == .square, !UIAccessibility.isReduceMotionEnabled { UIView.animate(springDuration: 0.25, animations: change) } else { change() }
        case .ended, .cancelled, .failed:
            guard isPinching else { return }
            isPinching = false
            collectionView.panGestureRecognizer.isEnabled = true
            pinch = nil
            grid?.onSize(layout.size)
        default: break
        }
    }

    // MARK: Choosing and opening

    /// Sent to the engine and not yet seen in its answers: older answers must not undo a tap.
    private var awaited: Set<UInt64>?
    private var sending: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var lastTouched: UInt64?

    private func showSelection(_ selection: LibraryState.Selection) {
        guard let grid, sending == nil, settling == nil, !isSweeping else { return }
        let engineIDs = Set(selection.ids)
        if let awaited, awaited != engineIDs { return }
        awaited = nil
        let wanted = grid.contents.isSelecting ? engineIDs : Set(selection.active.map { [$0] } ?? [])
        let shown = Set((collectionView.indexPathsForSelectedItems ?? []).compactMap { source?.itemIdentifier(for: $0) })
        guard wanted != shown else { return }
        for id in shown.subtracting(wanted) { if let path = source?.indexPath(for: id) { collectionView.deselectItem(at: path, animated: false) } }
        for id in wanted.subtracting(shown) {
            if let path = source?.indexPath(for: id) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        }
        if !grid.contents.isSelecting, view.window != nil { revealActive() }
    }

    private func selectionChanged(_ touched: UInt64?) {
        lastTouched = touched ?? lastTouched
        library.sendChoice = { [weak self] in self?.sendChoice() }
        settling?.cancel()
        settling = nil
        if isSweeping {
            // (a finger on its way passes many photos: the engine hears of them when it rests)
            settling = Task {
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                settling = nil
                sendSelection()
            }
        } else {
            sendSelection()
        }
    }

    /// A command is about to use the choice: the engine gets it at once.
    private func sendChoice() {
        settling?.cancel()
        sending?.cancel()
        (settling, sending) = (nil, nil)
        deliver()
    }

    private func sendSelection() {
        guard sending == nil else { return }
        sending = Task {
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            sending = nil
            deliver()
        }
    }

    private func deliver() {
        library.sendChoice = nil
        let ids = (collectionView.indexPathsForSelectedItems ?? []).sorted().compactMap { source?.itemIdentifier(for: $0) }
        let chosen = Set(ids)
        awaited = chosen
        let active = lastTouched.flatMap { chosen.contains($0) ? $0 : nil } ?? ids.last
        let sent = library.run(ids.isEmpty ? .selectNone : .select(ids, active: active))
        Task {
            await sent.value
            // Whatever the engine made of it is right.
            try? await Task.sleep(for: .seconds(1))
            if sending == nil, awaited == chosen {
                awaited = nil
                if let selection = grid?.contents.selection { showSelection(selection) }
            }
        }
    }

    private func selectAll(in section: Int) {
        guard layout.geometry.sections.indices.contains(section) else { return }
        let paths = layout.geometry.sections[section].items.indices.map { IndexPath(item: $0 - layout.geometry.sections[section].items.lowerBound, section: section) }
        let chosen = Set(collectionView.indexPathsForSelectedItems ?? [])
        let all = paths.allSatisfy(chosen.contains)
        for path in paths {
            if all { collectionView.deselectItem(at: path, animated: false) } else { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        }
        selectionChanged(nil)
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool { !isTapOfSweep }
    override func collectionView(_ collectionView: UICollectionView, shouldDeselectItemAt indexPath: IndexPath) -> Bool { !isTapOfSweep }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        selectionChanged(source?.itemIdentifier(for: indexPath))
    }

    override func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if collectionView.isEditing { selectionChanged(nil) }
    }

    override func collectionView(_ collectionView: UICollectionView, selectionFollowsFocusForItemAt indexPath: IndexPath) -> Bool { !collectionView.isEditing }

    override func collectionView(_ collectionView: UICollectionView, canPerformPrimaryActionForItemAt indexPath: IndexPath) -> Bool { !collectionView.isEditing }

    /// A tap, or Return on the photo in focus.
    override func collectionView(_ collectionView: UICollectionView, performPrimaryActionForItemAt indexPath: IndexPath) {
        guard let id = source?.itemIdentifier(for: indexPath), let cell = collectionView.cellForItem(at: indexPath) else { return }
        grid?.onOpen(GridPlace(photo: id, frame: cell.convert(cell.bounds, to: view), picture: Thumbnails.shared.last(id)))
    }

    /// The cell of the active photo, which the editor closes into.
    func cellToReturnTo() -> UIView? {
        collectionView.layoutIfNeeded()
        revealActive()
        collectionView.layoutIfNeeded()
        guard let active = grid?.contents.selection.active, let path = source?.indexPath(for: active) else { return nil }
        return collectionView.cellForItem(at: path)
    }

    // MARK: Choosing with a moving finger

    private var hold: HoldGesture?
    /// The finger or Pencil that is down, or was last; a mouse is not one.
    private var isTouch = false
    private var isHolding = false
    /// When the finger of a sweep went up. Over the photo where it came down, that is a tap to the grid, which would undo the choice.
    private var endedTouch: ContinuousClock.Instant?
    private var isTapOfSweep: Bool { isHolding || endedTouch.map { $0.duration(to: .now) < .milliseconds(300) } == true }
    private var sweep: Sweep?
    /// The system's own way, with a pointer.
    private var isSystemSweeping = false
    /// Once the menu is open the system takes the touch away, and lets it go on only as a drag. Then this drag, which carries nothing, is
    /// the finger.
    private var chooser: (any UIDragSession)?
    /// Where that drag was picked up, and what was chosen then.
    private var lifted: (photo: UInt64, before: Set<UInt64>)?
    private var isSweeping: Bool { sweep != nil || isSystemSweeping }

    private struct Sweep {
        var range: PhotoSweep
        /// The first one, and what was chosen before.
        let photo: UInt64, before: Set<UInt64>
        /// It began on a chosen photo and takes photos out.
        let isRemoving: Bool
    }
    private var scrolling: CADisplayLink?
    private var countedAt: CFTimeInterval = 0

    /// Whether a hold on it moves the chosen photos instead of choosing more.
    private func isChosen(_ path: IndexPath) -> Bool {
        collectionView.isEditing && collectionView.indexPathsForSelectedItems?.contains(path) == true
    }

    /// While the grid still moves, two fingers scroll it before they pinch.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer is UIPinchGestureRecognizer && other === collectionView.panGestureRecognizer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === hold else { return true }
        endedTouch = nil
        isTouch = touch.type == .direct || touch.type == .pencil
        return isTouch
    }

    /// Also in the narrow gap beside it.
    private func photo(near point: CGPoint) -> IndexPath? {
        [0, -4, 4].lazy.compactMap { self.collectionView.indexPathForItem(at: CGPoint(x: point.x + $0, y: point.y + $0)) }.first
    }

    private func startsHold() -> Bool {
        guard let hold, !isPinching, !collectionView.isDragging,
            let path = photo(near: collectionView.convert(hold.start, from: nil)), !isChosen(path)
        else { return false }
        takeTouch()
        return true
    }

    /// While photos are chosen, a finger that goes sideways at once chooses, or takes out what is chosen; up and down it scrolls.
    private func startsSideways() -> Bool {
        guard let hold, collectionView.isEditing, !isPinching, sweep == nil, chooser == nil,
            photo(near: collectionView.convert(hold.start, from: nil)) != nil
        else { return false }
        takeTouch()
        return true
    }

    private func takeTouch() {
        isHolding = true
        // (from now on the finger chooses, it does not scroll)
        collectionView.panGestureRecognizer.isEnabled = false
    }

    private func holdMoved() {
        guard sweep == nil, let hold, hold.way > 10, let place = layout.geometry.place(at: collectionView.convert(hold.start, from: nil)),
            ids.indices.contains(place)
        else { return }
        let before = chosen
        // (a hold on a chosen photo does not come here, it moves the photos)
        keepMenuClosed()
        beginSweep(from: ids[place], before: before, isRemoving: before.contains(ids[place]))
    }

    /// The menu may be about to open just as the finger moves. It would take the touch away, and the choice would end at its first photo:
    /// so all that waits for the same touch gives up, until the finger is up.
    private func keepMenuClosed() {
        let others = (collectionView.gestureRecognizers ?? []).filter { $0 !== hold && $0.isEnabled }
        others.forEach { $0.isEnabled = false }
        silenced += others
    }
    private var silenced: [UIGestureRecognizer] = []

    private func holdEnded() {
        isHolding = false
        if sweep != nil { endedTouch = ContinuousClock.now }
        silenced.forEach { $0.isEnabled = true }
        silenced = []
        collectionView.panGestureRecognizer.isEnabled = true
        if chooser == nil { endSweep() }
    }

    /// Outside of choosing only the active photo is marked, and that does not count.
    private var chosen: Set<UInt64> {
        collectionView.isEditing ? Set((collectionView.indexPathsForSelectedItems ?? []).compactMap { source?.itemIdentifier(for: $0) }) : []
    }

    private func beginSweep(from photo: UInt64, before: Set<UInt64>, isRemoving: Bool = false) {
        guard sweep == nil, let place = places[photo] else { return }
        sweep = Sweep(range: PhotoSweep(from: place), photo: photo, before: before, isRemoving: isRemoving)
        library.pace = .pause
        UIImpactFeedbackGenerator(style: .light, view: collectionView).impactOccurred()
        if !collectionView.isEditing {
            // (only the active photo is marked outside of choosing)
            for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
            collectionView.isEditing = true
            grid?.onSelecting(true)
        }
        choose([place], !isRemoving)
        selectionChanged(photo)
        let link = CADisplayLink(target: self, selector: #selector(followAndScroll))
        link.add(to: .main, forMode: .common)
        scrolling = link
    }

    private var finger: CGPoint? { chooser?.location(in: collectionView) ?? (isHolding ? hold?.location(in: collectionView) : nil) }

    private func followFinger() {
        guard var sweep, let finger, let place = layout.geometry.place(at: finger), place != sweep.range.last else { return }
        let change = sweep.range.move(to: place)
        self.sweep = sweep
        choose(change.added, !sweep.isRemoving)
        // (what the finger leaves again is as it was)
        choose(change.removed.filter { sweep.before.contains(ids[$0]) == sweep.isRemoving }, sweep.isRemoving)
        selectionChanged(ids[place])
    }

    private func choose(_ places: [Int], _ on: Bool) {
        for path in places.compactMap(layout.path) {
            if on { collectionView.selectItem(at: path, animated: false, scrollPosition: []) } else { collectionView.deselectItem(at: path, animated: false) }
        }
    }

    @objc private func followAndScroll(_ link: CADisplayLink) {
        // (each number draws the view around the grid anew, which takes longer the more photos there are)
        if link.timestamp - countedAt > max(0.2, Double(ids.count) / 20_000) {
            countedAt = link.timestamp
            library.countWhileSweeping(collectionView.indexPathsForSelectedItems?.count)
        }
        guard let finger else { return }
        followFinger()
        let inset = collectionView.adjustedContentInset, offset = collectionView.contentOffset.y
        let seen = collectionView.bounds.inset(by: inset)
        guard seen.height > 0 else { return }
        let speed = PhotoSweep.scrollSpeed(at: finger.y, seen: seen.minY...seen.maxY)
        guard speed != 0 else { return }
        let end = max(-inset.top, layout.geometry.height + inset.bottom - collectionView.bounds.height)
        let next = (offset + speed * (link.targetTimestamp - link.timestamp)).clamped(to: -inset.top...end)
        guard next != offset else { return }
        collectionView.contentOffset.y = next
        followFinger()
    }

    /// Photos came or went under the finger: the range goes on from its first photo.
    private func restartSweep() {
        guard let old = sweep else { return }
        guard let place = places[old.photo] else { return endSweep() }
        sweep = Sweep(range: PhotoSweep(from: place), photo: old.photo, before: old.before, isRemoving: old.isRemoving)
        choose(old.before.compactMap { places[$0] }, true)
        choose([place], !old.isRemoving)
        followFinger()
    }

    private func endSweep() {
        guard sweep != nil else { return }
        scrolling?.invalidate()
        scrolling = nil
        sweep = nil
        countedAt = 0
        library.countWhileSweeping(nil)
        settle()
        rest()
    }

    /// The finger is up: what the engine has not heard yet goes to it now.
    private func settle() {
        if settling != nil { selectionChanged(nil) } else if let selection = grid?.contents.selection { showSelection(selection) }
    }

    /// The system's own way is for the pointer: a finger is ours.
    override func collectionView(_ collectionView: UICollectionView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        !isTouch
    }

    override func collectionView(_ collectionView: UICollectionView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        isSystemSweeping = true
        guard !collectionView.isEditing else { return }
        collectionView.isEditing = true
        grid?.onSelecting(true)
    }

    override func collectionViewDidEndMultipleSelectionInteraction(_ collectionView: UICollectionView) {
        isSystemSweeping = false
        settle()
    }

    override func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard sweep == nil, let grid, let path = collectionView.indexPathForItem(at: point) ?? indexPaths.first, let id = source?.itemIdentifier(for: path) else { return nil }
        // The menu of a chosen photo is for all of them.
        let isChosen = grid.contents.isSelecting && grid.contents.selection.ids.contains(id)
        let sections = grid.menu(isChosen ? nil : [id], id)
        return UIContextMenuConfiguration(actionProvider: { _ in
            UIMenu(children: sections.map { section in
                let actions = section.actions.map { action in
                    UIAction(
                        title: action.title, image: UIImage(systemName: action.symbol), attributes: action.isDestructive ? .destructive : [],
                        state: action.isOn ? .on : .off
                    ) { _ in grid.perform(action.effect) }
                }
                return UIMenu(
                    title: section.title ?? "", image: section.title == nil ? nil : UIImage(systemName: section.symbol),
                    options: section.title == nil ? .displayInline : [], children: actions)
            })
        })
    }

    // MARK: Dragging photos to albums, and into order

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let contents = grid?.contents, let id = source?.itemIdentifier(for: indexPath) else { return [] }
        // A finger that holds and moves chooses photos; it takes along those that are chosen.
        let chooses = isTouch && !isChosen(indexPath)
        (collectionView.cellForItem(at: indexPath) as? PhotoCell)?.dimsWhileDragged = !chooses
        if chooses {
            guard sweep == nil else { return [] }
            lifted = (id, chosen)
            let nothing = UIDragItem(itemProvider: NSItemProvider())
            nothing.previewProvider = { nil }
            return [nothing]
        }
        return [dragItem(contents.isSelecting && contents.selection.ids.contains(id) ? contents.selection.ids : [id])]
    }

    func collectionView(
        _ collectionView: UICollectionView, itemsForAddingTo session: any UIDragSession, at indexPath: IndexPath, point: CGPoint
    ) -> [UIDragItem] {
        guard chooser == nil, let id = source?.itemIdentifier(for: indexPath), !session.items.contains(where: { ($0.localObject as? [UInt64])?.contains(id) == true })
        else { return [] }
        return [dragItem([id])]
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionWillBegin session: any UIDragSession) {
        guard let lifted, session.items.allSatisfy({ $0.localObject == nil }) else { return }
        chooser = session
        beginSweep(from: lifted.photo, before: lifted.before)
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: any UIDragSession) {
        lifted = nil
        library.endedDrags += 1
        for case let cell as PhotoCell in collectionView.visibleCells { cell.dimsWhileDragged = true }
        guard chooser != nil else { return }
        chooser = nil
        endSweep()
    }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: any UIDragSession) -> Bool {
        session.items.allSatisfy { $0.localObject == nil }
    }

    private func dragItem(_ ids: [UInt64]) -> UIDragItem {
        let provider = NSItemProvider()
        provider.register(LibraryDrag(photos: ids))
        let item = UIDragItem(itemProvider: provider)
        item.localObject = ids
        return item
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: any UIDropSession) -> Bool {
        grid?.contents.orderedAlbum != nil && session.localDragSession?.items.contains { $0.localObject is [UInt64] } == true
    }

    func collectionView(
        _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        UICollectionViewDropProposal(operation: .move, intent: .insertIntoDestinationIndexPath)
    }

    /// The photos go before the one they are dropped on, or to the end.
    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: any UICollectionViewDropCoordinator) {
        guard let album = grid?.contents.orderedAlbum else { return }
        let ids = coordinator.items.flatMap { $0.dragItem.localObject as? [UInt64] ?? [] }
        let before = coordinator.destinationIndexPath.flatMap { source?.itemIdentifier(for: $0) }
        guard !ids.isEmpty, before.map(ids.contains) != true else { return }
        library.run(.move(ids, before: before, inAlbum: album))
    }

    nonisolated deinit {}
}

/// A finger or Pencil that stays where it came down and then moves, or moves sideways at once. It never "recognizes" anything: the menu of a cell asks for its
/// content long before it opens, and that alone ends every other hold on the same touch. So this one only watches and calls back.
private final class HoldGesture: UIGestureRecognizer {
    /// The touch has been down long enough; `false` lets it go.
    var onHold: () -> Bool = { false }
    /// The touch went sideways before that; `false` lets it go.
    var onSideways: () -> Bool = { false }
    var onMove: () -> Void = {}
    var onEnd: () -> Void = {}
    private(set) var start = CGPoint.zero
    private var timer: Task<Void, Never>?
    private var isHeld = false
    private var began: TimeInterval = 0
    private static let delay = 0.35

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    /// How far the touch is from where it came down, on screen.
    var way: CGFloat {
        let now = location(in: view?.window)
        return hypot(now.x - start.x, now.y - start.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard numberOfTouches == 1 else { return stop() }
        start = location(in: view?.window)
        began = event.timestamp
        timer = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(Self.delay))) != nil, let self, !isHeld else { return }
            isHeld = onHold()
            if !isHeld { stop() }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if isHeld { return onMove() }
        guard way > 10 else { return }
        let now = location(in: view?.window)
        timer?.cancel()
        // (when the app was busy, the hold and the first step after it come together)
        let wasStill = (touches.first?.timestamp ?? event.timestamp) - began > Self.delay
        isHeld = wasStill ? onHold() : abs(now.x - start.x) > 1.5 * abs(now.y - start.y) && onSideways()
        if isHeld { onMove() } else { stop() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { stop() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { stop() }

    override func reset() {
        super.reset()
        finish()
    }

    private func stop() {
        finish()
        state = .failed
    }

    private func finish() {
        timer?.cancel()
        timer = nil
        guard isHeld else { return }
        isHeld = false
        onEnd()
    }

    nonisolated deinit {}
}
