import CoreGraphics

nonisolated enum GridStyle: String, CaseIterable, Sendable {
    /// Rows of one height that fill the width, photos uncropped.
    case justified
    case square
}

/// Where every photo and header of the grid is. Plain numbers, so 20 000 photos lay out in a few milliseconds.
nonisolated struct GridGeometry: Sendable {
    struct Section: Equatable, Sendable {
        var items: Range<Int>
        /// From the top of its header to the end of its last row.
        var top: Double
        var bottom: Double
    }

    static let sizes = 70.0...480.0
    /// Until the person pinches: three or four beside each other on an iPhone.
    @MainActor static var usualSize: Double { Device.isPhone ? 110 : 200 }

    private(set) var frames: [CGRect] = []
    private(set) var sections: [Section] = []
    private(set) var height = 0.0
    let header: Double

    /// `sections`: how many photos each has. `size`: about how high a photo is. `header` 0: none.
    init(width: Double, left: Double = 0, aspects: [Double], sections counts: [Int], style: GridStyle, size: Double, spacing: Double = 3, header: Double = 44) {
        self.header = header
        frames.reserveCapacity(aspects.count)
        let width = max(width, 1)
        var y = 0.0
        var first = 0

        func row(_ items: Range<Int>, height: Double) {
            var x = left
            for i in items {
                let w = style == .square ? height : height * Self.shown(aspects[i])
                frames.append(CGRect(x: x, y: y, width: w, height: height))
                x += w + spacing
            }
            y += height + spacing
        }

        for count in counts {
            let items = first..<min(first + max(count, 0), aspects.count)
            let top = y
            y += header
            switch style {
            case .square:
                let columns = max(1, Int(((width + spacing) / (size + spacing)).rounded()))
                let side = (width - Double(columns - 1) * spacing) / Double(columns)
                for start in stride(from: items.lowerBound, to: items.upperBound, by: columns) {
                    row(start..<min(start + columns, items.upperBound), height: side)
                }
            case .justified:
                var start = items.lowerBound
                var sum = 0.0
                /// So high are `n` photos that fill the row.
                func full(_ n: Int, _ sum: Double) -> Double { (width - Double(n - 1) * spacing) / sum }
                for i in items {
                    let aspect = Self.shown(aspects[i])
                    // The row ends before this photo when that comes nearer to the height wanted.
                    if i > start, full(i - start + 1, sum + aspect) <= size, full(i - start, sum) - size < size - full(i - start + 1, sum + aspect) {
                        row(start..<i, height: full(i - start, sum))
                        (start, sum) = (i, 0)
                    }
                    sum += aspect
                    if full(i - start + 1, sum) <= size {
                        row(start..<i + 1, height: full(i - start + 1, sum))
                        (start, sum) = (i + 1, 0)
                    }
                }
                if start < items.upperBound { row(start..<items.upperBound, height: size) }
            }
            sections.append(Section(items: items, top: top, bottom: y))
            first = items.upperBound
        }
        height = max(0, y - spacing)
    }

    /// Longer panoramas and strips are cut in the grid, else they would be lines.
    private static func shown(_ aspect: Double) -> Double { aspect.isFinite ? min(max(aspect, 0.4), 4) : 1 }

    /// The photos that touch the lines `from` to `to`.
    func items(from: Double, to: Double) -> Range<Int> {
        let first = frames.firstIndex(sorted: { $0.maxY >= from })
        let end = frames.firstIndex(sorted: { $0.minY > to })
        return first..<max(first, end)
    }

    /// The photo at a point, or the nearest one in its row; between two rows the nearer row's.
    func place(at point: CGPoint) -> Int? {
        guard !frames.isEmpty else { return nil }
        var row = items(from: point.y, to: point.y)
        if row.isEmpty {
            let after = min(row.lowerBound, frames.count - 1), before = max(row.lowerBound - 1, 0)
            let nearer = frames[after].minY - point.y < point.y - frames[before].maxY ? after : before
            row = items(from: frames[nearer].midY, to: frames[nearer].midY)
        }
        return row.last { frames[$0].minX <= point.x } ?? row.first
    }

    func sections(from: Double, to: Double) -> Range<Int> {
        let first = sections.firstIndex(sorted: { $0.bottom >= from })
        let end = sections.firstIndex(sorted: { $0.top > to })
        return first..<max(first, end)
    }

    /// A header stays at the line `top` while its photos pass below it.
    func header(of section: Int, stickingAt top: Double, width: Double) -> CGRect {
        let s = sections[section]
        let y = min(max(top, s.top), max(s.top, s.bottom - header))
        return CGRect(x: 0, y: y, width: width, height: header)
    }
}

private nonisolated extension Array {
    /// The first element for which `is` holds, given that it holds for all after it too.
    func firstIndex(sorted is: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if `is`(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
