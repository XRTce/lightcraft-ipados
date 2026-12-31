import UIKit

/// Lays out ``GridGeometry`` in a collection view, with headers that stay at the top while their photos pass.
final class PhotoLayout: UICollectionViewLayout {
    // (`invalidateLayout()` alone does not count as "everything", so `prepare` would keep the old frames)
    var style = GridStyle.justified { didSet { if style != oldValue { isStale = true; invalidateLayout() } } }
    var size = 200.0 { didSet { if size != oldValue { isStale = true; invalidateLayout() } } }
    /// Of all photos in order, and how many each section has. Set with the snapshot.
    var aspects: [Double] = []
    var counts: [Int] = []
    var hasHeaders = false

    private(set) var geometry = GridGeometry(width: 1, aspects: [], sections: [], style: .square, size: 100)
    private var laidOut: (width: CGFloat, left: CGFloat) = (0, 0)
    private var isStale = true
    /// The photo in the middle before the width changed; the controller brings it back there.
    var photoToKeep: Int?

    static let header = UICollectionView.elementKindSectionHeader

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let left = collectionView.safeAreaInsets.left
        let width = collectionView.bounds.width - left - collectionView.safeAreaInsets.right
        let header = hasHeaders ? max(48, UIFontMetrics(forTextStyle: .headline).scaledValue(for: 40, compatibleWith: collectionView.traitCollection)) : 0
        guard isStale || laidOut.width != width || laidOut.left != left || geometry.header != header else { return }
        // (a grid at its top stays there)
        let isAtTop = collectionView.bounds.minY <= -collectionView.adjustedContentInset.top + 1
        if laidOut.width != 0, laidOut.width != width, !geometry.frames.isEmpty, !isAtTop {
            photoToKeep = photoToKeep ?? geometry.items(from: collectionView.bounds.midY, to: collectionView.bounds.midY).first
        }
        laidOut = (width, left)
        isStale = false
        geometry = GridGeometry(
            width: width, left: left, aspects: aspects, sections: counts, style: style, size: size, header: header)
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything || context.invalidateDataSourceCounts { isStale = true }
        super.invalidateLayout(with: context)
    }

    override var collectionViewContentSize: CGSize { CGSize(width: collectionView?.bounds.width ?? 0, height: geometry.height) }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        var found: [UICollectionViewLayoutAttributes] = []
        for section in geometry.sections(from: rect.minY, to: rect.maxY) {
            let items = geometry.sections[section].items
            let seen = geometry.items(from: rect.minY, to: rect.maxY).clamped(to: items)
            for item in seen {
                let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item - items.lowerBound, section: section))
                attributes.frame = geometry.frames[item]
                found.append(attributes)
            }
            if hasHeaders { found.append(header(section)) }
        }
        return found
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard let item = index(of: indexPath) else { return nil }
        let attributes = UICollectionViewLayoutAttributes(forCellWith: indexPath)
        attributes.frame = geometry.frames[item]
        return attributes
    }

    override func layoutAttributesForSupplementaryView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        hasHeaders && geometry.sections.indices.contains(indexPath.section) ? header(indexPath.section) : nil
    }

    private func header(_ section: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forSupplementaryViewOfKind: Self.header, with: IndexPath(item: 0, section: section))
        let top = (collectionView?.contentOffset.y ?? 0) + (collectionView?.adjustedContentInset.top ?? 0)
        attributes.frame = geometry.header(of: section, stickingAt: top, width: laidOut.width).offsetBy(dx: laidOut.left, dy: 0)
        attributes.zIndex = 10
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    /// Scrolling moves only the headers on screen.
    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if hasHeaders {
            let shown = geometry.sections(from: newBounds.minY, to: newBounds.maxY)
            context.invalidateSupplementaryElements(ofKind: Self.header, at: shown.map { IndexPath(item: 0, section: $0) })
        }
        return context
    }

    /// Between index paths and places in the whole grid.
    func index(of path: IndexPath) -> Int? {
        guard geometry.sections.indices.contains(path.section) else { return nil }
        let items = geometry.sections[path.section].items
        let index = items.lowerBound + path.item
        return items.contains(index) ? index : nil
    }

    func path(of index: Int) -> IndexPath? {
        geometry.sections.firstIndex { $0.items.contains(index) }.map { IndexPath(item: index - geometry.sections[$0].items.lowerBound, section: $0) }
    }

    nonisolated deinit {}
}
