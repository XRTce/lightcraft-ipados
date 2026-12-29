import SwiftUI

/// What scripts/licenses.py found: the engine's notice, and every library in the app with its licence.
nonisolated struct Licences: Decodable, Sendable {
    nonisolated struct Library: Decodable, Identifiable, Sendable {
        let name: String, version: String, license: String, url: String?, texts: [Int]
        var id: String { "\(name) \(version)" }
    }
    let notice: String
    let crates: [Library]
    let texts: [String]

    static func load() async -> Licences? {
        guard let file = Bundle.main.url(forResource: "Licenses", withExtension: "json") else { return nil }
        return await Task.detached { try? JSONDecoder().decode(Licences.self, from: Data(contentsOf: file)) }.value
    }
}

struct LicencesView: View {
    @State private var licences: Licences?
    @State private var isMissing = false
    @State private var search = ""

    var body: some View {
        List {
            if let licences {
                Section {
                    NavigationLink("LightCraft") { LicenceText(title: "LightCraft", text: licences.notice, url: Links.upstream) }
                }
                Section("Libraries") {
                    ForEach(licences.crates.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { library in
                        NavigationLink {
                            LicenceText(
                                title: library.name, text: library.texts.map { licences.texts[$0] }.joined(separator: "\n\n———\n\n"),
                                url: library.url.flatMap(URL.init(string:)))
                        } label: {
                            LabeledContent(library.name) { Text(library.license) }
                        }
                    }
                }
            } else if isMissing {
                Text("The licences are in the source code.")
            }
        }
        .overlay { if licences == nil, !isMissing { ProgressView() } }
        .searchable(text: $search)
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            licences = await Licences.load()
            isMissing = licences == nil
        }
    }
}

private struct LicenceText: View {
    let title: String
    let text: String
    let url: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let url { Link("Source Code", destination: url) }
                Text(verbatim: text).font(.footnote).textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
