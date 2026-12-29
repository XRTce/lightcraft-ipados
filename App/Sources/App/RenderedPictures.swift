import CoreGraphics
import Foundation
import LightCraftBridge
import UIKit

/// The editor's settled pictures of the last photos and of those around them, so that going back and forth takes no longer
/// than a frame. What is kept is exactly what the editor would render again; anything that changes a photo makes its picture
/// worthless, by its version.
final class RenderedPictures {
    struct Kept {
        let picture: LoupePicture
        let histogram: [Float]
        let map: PhotoMap
        /// The engine's for this picture (``Engine/viewKey(_:hdr:)``).
        let key: UInt64
    }

    /// What a picture is of. Only whole, cropped pictures without anything drawn over them are kept.
    nonisolated struct Key: Hashable, Sendable {
        var photo: UInt64
        var pixels: CGSize
        var hdr: Bool
    }

    private struct Entry { let kept: Kept; let version: Int; let bytes: Int }
    private var entries: [Key: Entry] = [:]
    /// The one used last is at the end.
    private var order: [Key] = []
    private let limit: Int
    private var warnings: (any NSObjectProtocol)?

    /// `limit` in bytes: by default an eighth of what the app may use, and never more than a dozen large pictures.
    init(limit: Int = Int(min(Memory.limit / 8, 320 << 20))) {
        self.limit = limit
        warnings = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.empty() }
        }
    }

    isolated deinit { if let warnings { NotificationCenter.default.removeObserver(warnings) } }

    var count: Int { entries.count }

    func picture(_ key: Key, version: Int) -> Kept? {
        guard let entry = entries[key] else { return nil }
        guard entry.version == version else { drop(key); return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.kept
    }

    /// `version`: the photo's from before the picture was asked for, so that a change meanwhile is noticed.
    func keep(_ kept: Kept, as key: Key, version: Int) {
        drop(key)
        let bytes = Int(kept.picture.size.width) * Int(kept.picture.size.height) * (kept.picture.isHDR ? 8 : 4)
        guard bytes <= limit else { return }
        entries[key] = Entry(kept: kept, version: version, bytes: bytes)
        order.append(key)
        while entries.values.reduce(0, { $0 + $1.bytes }) > limit, let oldest = order.first { drop(oldest) }
    }

    func empty() { (entries, order) = ([:], []) }

    private func drop(_ key: Key) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }
}
