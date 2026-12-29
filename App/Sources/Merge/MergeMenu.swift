import SwiftUI
import os

/// Menu items that merge `photos`: HDR, panorama, HDR panorama.
struct MergeMenu: View {
    let photos: [UInt64]
    @Environment(Router.self) private var router
    @Environment(MergeModel.self) private var merger

    var body: some View {
        Menu("Merge Photos", systemImage: "square.stack.3d.down.right") {
            item("HDR…", "sun.max", .hdr)
            item("Panorama…", "pano", .panorama)
            item("HDR Panorama…", "pano.badge.play", .hdrPanorama)
        }
        .disabled(photos.count < 2 || merger.isRunning)
        .accessibilityIdentifier("merge-menu")
    }

    private func item(_ title: LocalizedStringKey, _ symbol: String, _ kind: MergeKind) -> some View {
        Button(title, systemImage: symbol) { router.output = .merge(kind, photos) }
            .disabled(photos.count < kind.least)
            .accessibilityIdentifier("merge-\(kind.rawValue)")
    }
}

/// What this app may still take before iPadOS ends it; 0 when unknown.
nonisolated func availableMemory() -> UInt64 { UInt64(max(os_proc_available_memory(), 0)) }
