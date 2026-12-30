import SwiftUI

/// The grid's order, headers and look.
struct SortMenu: View {
    /// (handed over: a toolbar is built anew when the window becomes narrow or wide, for a moment without the environment)
    let library: LibraryModel
    @Binding var style: GridStyle

    private var keys: [(id: String, title: LocalizedStringKey)] {
        var keys: [(String, LocalizedStringKey)] = [
            ("captureDate", "Date Taken"), ("importDate", "Date Imported"), ("editDate", "Date Edited"), ("fileName", "File Name"), ("rating", "Rating"),
            ("flag", "Flag"), ("fileSize", "File Size"), ("random", "Random"),
        ]
        if library.ordinaryAlbum != nil { keys.append(("custom", "Custom Order")) }
        if PhotoSource(library.state) == .recentlyDeleted { keys.append(("deleteDate", "Date Deleted")) }
        return keys
    }

    var body: some View {
        let sort = library.state.sort
        Menu("Sort and View", systemImage: "arrow.up.arrow.down") {
            Picker("Layout", selection: $style) {
                Label("Whole Photos", systemImage: "rectangle.grid.3x2").tag(GridStyle.justified)
                Label("Squares", systemImage: "square.grid.3x3").tag(GridStyle.square)
            }
            .pickerStyle(.inline)
            Picker("Sort By", selection: Binding { sort.key } set: { library.run(.sort(key: $0)) }) {
                ForEach(keys, id: \.id) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.inline)
            Picker("Direction", selection: Binding { sort.ascending } set: { library.run(.sort(ascending: $0)) }) {
                Label("Ascending", systemImage: "arrow.up").tag(true)
                Label("Descending", systemImage: "arrow.down").tag(false)
            }
            .pickerStyle(.inline)
            if let album = library.ordinaryAlbum, sort.key != "custom" {
                Button("Use This Order as Custom Order", systemImage: "list.number") {
                    library.run(.setOrder(library.photos.map(\.id), ofAlbum: album))
                    library.run(.sort(key: "custom"))
                }
            }
            if sort.key == "random" { Button("Shuffle Again", systemImage: "shuffle") { library.run(.shuffle) } }
            Picker("Date Headers", selection: Binding { sort.group } set: { library.run(.sort(group: $0)) }) {
                Text("Automatic").tag("auto")
                Text("Days").tag("day")
                Text("Months").tag("month")
                Text("Years").tag("year")
                Text("None").tag("none")
            }
            .pickerStyle(.menu)
        }
        .accessibilityIdentifier("sort-menu")
    }
}
