import SwiftUI
import UniformTypeIdentifiers

/// The sheets of the actions on photos' files.
struct FileSheets: ViewModifier {
    @Binding var renaming: [UInt64]?
    @Binding var moving: FilesToMove?
    /// The photo whose file is looked for.
    @Binding var locating: UInt64?
    @Binding var namesLabels: Bool
    @Environment(LibraryModel.self) private var library
    @Environment(StorageModel.self) private var storage
    /// (the importer closes before it answers)
    @State private var sought: UInt64?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }) { if let renaming { RenameSheet(photos: renaming) } }
            .sheet(item: $moving) { FolderChooser(moving: $0) }
            .sheet(isPresented: $namesLabels) { LabelNamesView() }
            .onChange(of: locating) { if let locating { sought = locating } }
            .fileImporter(isPresented: Binding { locating != nil } set: { if !$0 { locating = nil } }, allowedContentTypes: [.image, .rawImage, .movie, .data]) { picked in
                guard case .success(let file) = picked, let photo = sought else { return }
                Task { await relink(photo, to: file) }
            }
    }

    private func relink(_ photo: UInt64, to file: URL) async {
        let open = storage.folders.filter(storage.isConnected).map(\.path)
        await library.report {
            let path = try await Task.detached { try FoundOriginal.place(file, open: open) }.value
            try await library.engine?.run(.relink(photo, to: path))
        }
        library.redrawAll()
        await storage.refresh()
    }
}
