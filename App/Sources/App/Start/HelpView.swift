import SwiftUI

/// The app in a few minutes: what is not obvious from looking at it.
struct HelpView: View {
    /// Inside the settings, which have a Done button.
    var isPushed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router: Router?

    var body: some View {
        if isPushed { list } else {
            NavigationStack {
                list.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .presentationSizing(.form)
        }
    }

    private var list: some View {
        List {
            topic("Getting Photos In", "square.and.arrow.down", [
                "Import copies photos from a memory card, a drive, a camera or your Photos library. Every copy is checked before the original may be removed.",
                "You can also drop photos on the grid from another app.",
                "HDR Brackets in the sidebar lists every series of exposures in the library, to merge whenever you like.",
            ])
            topic("Choosing the Best", "flag", [
                "Go Through Photos shows them one by one. Swipe left for the next, up to pick, down to reject. The settings change what swipes do.",
                "Compare puts two or more photos beside each other; zooming one zooms all.",
            ])
            if Device.isPhone {
                topic("Editing", "slider.horizontal.3", [
                    "Drag anywhere on a slider's row. Move the finger away from the row to go finer. Double-tap a slider to reset it, and tap its number to type one.",
                    "Edits never change the original. Undo goes back as far as you like, and Versions keeps states you want to return to.",
                    "Swipe left or right for the next or previous photo. Rest a finger on the photo to see it without its edits.",
                    "Masks, retouching and curves are made on an iPad or a Mac. What was done there shows here, and stays when you go on editing.",
                ])
                topic("Remote", "av.remote", [
                    "Remote shows the photo that is open on your iPad or Mac, and controls it: swipe for the next one, rate it, move its sliders. Continue Here takes it over.",
                    "Both devices need sync with the same Immich account, turned on once, and the same Wi-Fi.",
                ])
            } else {
                topic("Editing", "slider.horizontal.3", [
                    "Drag anywhere on a slider's row. Move the finger away from the row to go finer. Double-tap a slider to reset it, and tap its number to type one.",
                    "Edits never change the original. Undo goes back as far as you like, and Versions keeps states you want to return to.",
                    "Two fingers zoom and move the photo in every tool.",
                    "Swipe left or right for the next or previous photo. Rest a finger on the photo to see it without its edits; the button above it switches them off and on.",
                    "While you paint, crop or remove, one finger belongs to the tool.",
                ])
                topic("Several Windows", "macwindow.on.rectangle", [
                    "File, Open Photo in New Window in the menu bar puts a photo beside the grid. All windows show the same library, and a change in one is in all.",
                    "On a connected display, the photo you are working on fills the screen.",
                ])
            }
            topic("Your Files", "folder", [
                "The library is in the Files app, in the LightCraft folder. Do not rename or move anything in there by hand.",
                "A library backup in the settings copies it to a drive and later only what is new.",
            ])
            if !Device.isPhone { Section { NavigationLink("Keyboard Shortcuts") { ShortcutsView(isPushed: true) } } }
        }
        .navigationTitle("LightCraft Help")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func topic(_ title: LocalizedStringKey, _ symbol: String, _ lines: [LocalizedStringKey]) -> some View {
        Section {
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($1) }
        } header: {
            Label(title, systemImage: symbol)
        }
    }
}

/// Every key, by menu, from the same table as the menu bar.
struct ShortcutsView: View {
    var isPushed = false
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        if isPushed { list } else {
            NavigationStack {
                list.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .presentationSizing(.form)
        }
    }

    private var list: some View {
        List {
            ForEach(MenuPlace.allCases, id: \.self) { place in
                let items = Shortcut.items(in: place).filter { Keys($0.keys) != nil && matches($0) }
                if !items.isEmpty {
                    Section(place.title) {
                        ForEach(items, id: \.id) { item in
                            LabeledContent {
                                Text(verbatim: Keys.symbols(item.keys)).monospaced().foregroundStyle(Design.quiet)
                            } label: {
                                if let title = item.title { Text(title) }
                            }
                        }
                    }
                }
            }
            if search.isEmpty {
                Section { Text("With Shift, a flag, rating or label key also goes to the next photo.") }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle("Keyboard Shortcuts")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("shortcuts")
    }

    private func matches(_ item: Shortcut) -> Bool {
        search.isEmpty || item.title.map { String(localized: $0).localizedCaseInsensitiveContains(search) } == true
    }
}

private extension MenuPlace {
    var title: LocalizedStringKey {
        switch self {
        case .app: "App"
        case .file: "File"
        case .edit: "Edit"
        case .photo: "Photo"
        case .rating: "Rating"
        case .go: "Go"
        case .view: "View"
        case .tools: "Tools"
        case .help: "Help"
        }
    }
}
