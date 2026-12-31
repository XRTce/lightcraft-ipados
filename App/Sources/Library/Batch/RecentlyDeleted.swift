import SwiftUI

/// Over the grid of Recently Deleted: what it is, and how to empty it.
struct RecentlyDeletedBar: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var asking = false

    private nonisolated struct Emptied: Decodable, Sendable { let deleted: Int; let keptPaths: [String] }

    var body: some View {
        HStack {
            Text("Photos stay here until you empty it.").font(.subheadline).foregroundStyle(Design.quiet)
            Spacer()
            Button("Empty…", role: .destructive) { asking = true }
                .buttonStyle(.glass)
                .disabled(library.photos.isEmpty)
                .accessibilityIdentifier("empty-deleted")
        }
        .padding(.horizontal, Design.margin)
        .padding(.vertical, 6)
        .confirmationDialog("Empty Recently Deleted?", isPresented: $asking, titleVisibility: .visible) {
            Button("Remove Photos and Delete Their Files", role: .destructive) { Task { await empty(deletingFiles: true) } }
            Button("Remove Photos, Keep Files", role: .destructive) { Task { await empty(deletingFiles: false) } }
        } message: {
            Text("You can undo this for ten minutes, then the files are gone for good. Files on cards and drives are never deleted.")
        }
    }

    /// The engine names the files no other photo uses. Only copies in this app's own folder are deleted.
    private func empty(deletingFiles: Bool) async {
        guard let emptied: Emptied = await library.ask(.emptyRecentlyDeleted) else { return }
        let failed = await library.emptiedFiles.take(deletingFiles ? emptied.keptPaths : [])
        router.say(counted("^[\(emptied.deleted) photo](inflect: true) removed"), canUndo: true)
        if failed > 0 { library.failure = String(localized: "\(failed) files could not be deleted. They are still in Files.") }
    }
}
