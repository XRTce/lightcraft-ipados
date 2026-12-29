import SwiftUI

/// Everything that takes `photos` out of the library: export, print, slideshow.
struct ExportButton: View {
    let photos: [UInt64]
    @Environment(Router.self) private var router
    @Environment(ExportModel.self) private var exporter
    @Environment(LibraryModel.self) private var library

    private var isVideo: Bool { library.photos.first { $0.id == photos.first }?.video == true }

    var body: some View {
        Menu("Export", systemImage: "square.and.arrow.up") {
            Button("Export…", systemImage: "square.and.arrow.up") { router.output = .export(photos) }
                .accessibilityIdentifier("export-open")
            if let last = exporter.last {
                Button { exporter.exportAgain(photos) } label: {
                    Label("Export Again", systemImage: "arrow.clockwise")
                    Text("To “\(last.place)”")
                }
                .keyboardShortcut("e")
                .disabled(exporter.isRunning)
                .accessibilityIdentifier("export-again")
            }
            if photos.count == 1, let photo = photos.first, !isVideo {
                Button("Copy Photo", systemImage: "doc.on.doc") { exporter.copy(photo) }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .disabled(exporter.isCopying)
                    .accessibilityIdentifier("export-copy")
                Button("Edit in Another App…", systemImage: "arrow.up.forward.app") { router.output = .external(photo) }
                    .accessibilityIdentifier("external-open")
            }
            Divider()
            Button("Print…", systemImage: "printer") { router.output = .print(photos) }
                .accessibilityIdentifier("print-open")
            Button("Slideshow", systemImage: "play.rectangle") { router.slideshow = Slideshow(photos: photos) }
                .accessibilityIdentifier("slideshow-open")
        }
        .disabled(photos.isEmpty)
        .accessibilityIdentifier("export-menu")
    }
}
