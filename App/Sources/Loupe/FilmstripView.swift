import LightCraftBridge
import SwiftUI
import UIKit

/// Below the photo in the editor: flag, stars and label, and the photos before and after it.
struct FilmstripView: View {
    let editor: EditorModel
    @AppStorage("filmstrip.shown") private var isShown = true
    @State private var width = 0.0

    var body: some View {
        let library = editor.library
        // (read here, so that a new version alone also updates the strip)
        let (all, each) = (library.version, library.versions)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if let photo = library.photos.first(where: { $0.id == editor.photo }) {
                    CullBar(photo: GridPhotoMarks(photo), isCompact: width < 520)
                }
                Spacer(minLength: 0)
                if library.isAutoSyncing, library.state.selection.ids.count > 1 {
                    Button { library.setAutoSync(false) } label: {
                        Label("Editing \(library.state.selection.ids.count) Together", systemImage: "xmark.circle.fill").lineLimit(1).font(.subheadline)
                    }
                    .frame(minHeight: Design.row)
                    .accessibilityHint("Edit only this photo")
                    .accessibilityIdentifier("auto-sync")
                }
                Button { withAnimation(.snappy) { isShown.toggle() } } label: {
                    Image(systemName: isShown ? "chevron.down" : "film.stack").frame(width: Design.row, height: Design.row).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect()
                .accessibilityLabel(isShown ? "Hide Filmstrip" : "Show Filmstrip")
            }
            // (in the narrowest window the targets alone fill the width)
            .padding(.horizontal, width < 520 ? 0 : 8)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            if isShown {
                Filmstrip(
                    photos: library.photos, current: editor.photo, engine: library.engine, version: { all + each[$0, default: 0] }, onSelect: editor.show
                )
                .frame(height: Filmstrip.height + 8)
            }
        }
        .background(Design.panel)
    }
}

private struct Filmstrip: UIViewRepresentable {
    static let height = 64.0
    let photos: [GridPhoto]
    let current: UInt64?
    let engine: Engine?
    let version: (UInt64) -> Int
    let onSelect: (UInt64) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: Self.height, height: Self.height)
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.backgroundColor = .clear
        view.showsHorizontalScrollIndicator = false
        view.register(PhotoCell.self, forCellWithReuseIdentifier: "photo")
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "filmstrip"
        return view
    }

    func updateUIView(_ view: UICollectionView, context: Context) { context.coordinator.show(self, in: view) }

    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        private var strip: Filmstrip?

        func show(_ strip: Filmstrip, in view: UICollectionView) {
            let old = self.strip
            self.strip = strip
            if old?.photos.map(\.id) != strip.photos.map(\.id) {
                view.reloadData()
                view.layoutIfNeeded()
            } else {
                for path in view.indexPathsForVisibleItems { (view.cellForItem(at: path) as? PhotoCell).map { fill($0, path.item) } }
            }
            guard old?.current != strip.current || old?.photos.count != strip.photos.count else { return }
            guard let index = strip.photos.firstIndex(where: { $0.id == strip.current }) else { return }
            // (without a size yet, scrolling has no effect; the first layout pass comes right after)
            let isFirst = old == nil
            let move = { view.selectItem(at: IndexPath(item: index, section: 0), animated: !isFirst, scrollPosition: .centeredHorizontally) }
            if isFirst { DispatchQueue.main.async { if view.numberOfItems(inSection: 0) > index { move() } } } else { move() }
        }

        private func fill(_ cell: PhotoCell, _ index: Int) {
            guard let strip, strip.photos.indices.contains(index) else { return }
            let photo = strip.photos[index]
            cell.show(PhotoCell.Contents(photo: photo, version: strip.version(photo.id)), pixels: 200, engine: strip.engine)
            cell.accessibilityIdentifier = "filmstrip-photo"
        }

        func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { strip?.photos.count ?? 0 }

        func collectionView(_ view: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
            let cell = view.dequeueReusableCell(withReuseIdentifier: "photo", for: path)
            if let cell = cell as? PhotoCell { fill(cell, path.item) }
            return cell
        }

        func collectionView(_ view: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt path: IndexPath) {
            if let cell = cell as? PhotoCell { fill(cell, path.item) }
        }

        func collectionView(_ view: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt path: IndexPath) {
            (cell as? PhotoCell)?.stop()
        }

        func collectionView(_ view: UICollectionView, didSelectItemAt path: IndexPath) {
            if let photo = strip?.photos[path.item] { strip?.onSelect(photo.id) }
        }

        nonisolated deinit {}
    }
}
