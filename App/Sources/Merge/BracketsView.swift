import LightCraftBridge
import SwiftUI

/// Every exposure bracket in the library, to merge now what was not merged after its import.
struct BracketsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(MergeModel.self) private var merger
    @Environment(Router.self) private var router
    /// `nil`: not looked for yet.
    @State private var brackets: [Bracket]?

    private var open: [Bracket] { (brackets ?? []).filter { $0.merged == nil } }

    private struct Change: Equatable { let isOpen: Bool; let photos: [UInt64]; let isMerging: Bool }
    private var change: Change { Change(isOpen: library.engine != nil, photos: library.photos.map(\.id), isMerging: merger.isRunning) }

    var body: some View {
        Group {
            if let brackets {
                if brackets.isEmpty {
                    ContentUnavailableView(
                        "No HDR Brackets", systemImage: "square.stack.3d.down.right",
                        description: Text("Photos taken right after each other at different exposures appear here."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) { ForEach(brackets, id: \.photos) { BracketRow(bracket: $0) } }.padding()
                    }
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("HDR Brackets")
        .toolbar {
            if open.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Button("Merge All \(open.count)…") { router.output = .merge(.hdr, open.flatMap(\.photos)) }
                        .disabled(merger.isRunning)
                        .accessibilityIdentifier("brackets-merge-all")
                }
            }
        }
        .task(id: change) {
            guard let engine = library.engine else { return }
            await library.report { brackets = try await engine.allBrackets() }
        }
    }
}

private struct BracketRow: View {
    let bracket: Bracket
    @Environment(MergeModel.self) private var merger
    @Environment(Router.self) private var router

    /// The camera's clock, in no time zone.
    private var taken: String? {
        bracket.captured.flatMap { try? Date($0.prefix(19) + "Z", strategy: .iso8601) }.map {
            $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: bracket.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 8) {
                        Text("^[\(bracket.photos.count) photo](inflect: true)")
                        if let taken { Text(verbatim: taken) }
                    }
                    .font(.footnote).foregroundStyle(Design.quiet)
                }
                Spacer(minLength: 0)
                if let merged = bracket.merged {
                    Button("Open Merged Photo") { router.edit(merged) }.accessibilityIdentifier("bracket-open")
                } else {
                    Button("Merge…") { router.output = .merge(.hdr, bracket.photos) }
                        .disabled(merger.isRunning)
                        .accessibilityLabel(Text("Merge \(bracket.name)…"))
                        .accessibilityIdentifier("bracket-merge")
                }
            }
            .buttonStyle(.bordered)
            ScrollView(.horizontal) {
                HStack(spacing: 6) { ForEach(bracket.photos, id: \.self) { BracketFrame(photo: $0) } }
            }
            .scrollIndicators(.hidden)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
    }
}

private struct BracketFrame: View {
    let photo: UInt64
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var image: CGImage?

    var body: some View {
        Button { router.edit(photo) } label: {
            Color(.tertiarySystemBackground)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                .frame(width: 132, height: 88)
                .clipShape(.rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(library.photos.first { $0.id == photo }?.name ?? String(localized: "Photo"))
        .task(id: library.version(of: photo)) { image = try? await library.engine?.thumbnail(photo, longEdge: 320) }
    }
}
