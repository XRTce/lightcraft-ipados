import SwiftUI

/// Instead of the grid while the library has no photos.
struct WelcomeView: View {
    @Environment(Router.self) private var router

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image("Mark").resizable().scaledToFit().frame(width: 96, height: 96).clipShape(.rect(cornerRadius: 22)).accessibilityHidden(true)
                Text("Welcome to LightCraft").font(.largeTitle.bold()).multilineTextAlignment(.center)
                Text("Import some photos, tap one, and edit. Your originals are never changed.").foregroundStyle(Design.quiet).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 12) {
                    button("From Photos", "photo.on.rectangle.angled", "welcome-photos", .importFromPhotos).buttonStyle(.glassProminent).foregroundStyle(Design.onAccent)
                    button("From a Card or Camera", "camera", "welcome-camera", .importPhotos).buttonStyle(.glass)
                    button("From a Drive or Folder", "folder", "welcome-files", .importFromFiles).buttonStyle(.glass)
                }
                .padding(.top, 8)
                Button("How LightCraft Works") { router.page = .help }.frame(minHeight: Design.row)
            }
            .frame(maxWidth: 380)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    private func button(_ title: LocalizedStringKey, _ symbol: String, _ id: String, _ request: Router.Request) -> some View {
        Button { router.request = request } label: { Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 32) }
            .controlSize(.large)
            .accessibilityIdentifier(id)
    }
}
