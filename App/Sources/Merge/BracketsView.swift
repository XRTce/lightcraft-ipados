import LightCraftBridge
import SwiftUI

/// Every exposure bracket in the library, to merge now what was not merged after its import, and to put right what was found wrong.
struct BracketsView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(MergeModel.self) private var merger
    @Environment(Router.self) private var router
    /// `nil`: not looked for yet.
    @State private var brackets: [Bracket]?
    /// The bracket being changed, by its first photo.
    @State private var editing: UInt64?
    /// What takes back each change made here.
    @State private var undo: [String] = []
    @State private var isEdited = false
    @State private var asksToForget = false

    private var open: [Bracket] { (brackets ?? []).filter { $0.merged == nil } }

    private struct Change: Equatable { let isOpen: Bool; let photos: [UInt64]; let isMerging: Bool; let taken: Int }
    private var change: Change { Change(isOpen: library.engine != nil, photos: library.photos.map(\.id), isMerging: merger.isRunning, taken: library.shelfTaken) }

    var body: some View {
        Group {
            if let brackets {
                if brackets.isEmpty {
                    ContentUnavailableView(
                        "No HDR Brackets", systemImage: "square.stack.3d.down.right",
                        description: Text("Photos taken right after each other at different exposures appear here."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(brackets, id: \.photos) { bracket in
                                BracketRow(bracket: bracket, isEditing: Binding { editing == bracket.photos.first } set: { editing = $0 ? bracket.photos.first : nil }) {
                                    change(bracket, into: $0)
                                }
                            }
                        }
                        .padding()
                    }
                    .remembersScroll("brackets")
                }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("HDR Brackets")
        .toolbar {
            if isEdited || !undo.isEmpty {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Undo", systemImage: "arrow.uturn.backward", action: takeBack).disabled(undo.isEmpty).accessibilityIdentifier("brackets-undo")
                    Button("Find All Again…", systemImage: "arrow.clockwise") { asksToForget = true }.disabled(!isEdited).accessibilityIdentifier("brackets-again")
                }
            }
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
            await library.report { try await load(engine) }
        }
        .confirmationDialog("Find All Brackets Again?", isPresented: $asksToForget, titleVisibility: .visible) {
            Button("Find Again") { edit { try await $0.restoreBracketEdits("") } }
        } message: {
            Text("Your changes to the brackets are forgotten. Photos and merged photos stay.")
        }
    }

    private func load(_ engine: Engine) async throws { (brackets, isEdited) = (try await engine.allBrackets(), try await engine.hasBracketEdits()) }

    /// The photos of `bracket` are in `sets` from now on, and the others of it in none.
    private func change(_ bracket: Bracket, into sets: [[UInt64]]) {
        if !sets.contains(where: { $0.count > 1 }) { editing = nil }
        edit { try await $0.editBracket(bracket.photos, into: sets) }
    }

    /// `work` returns what takes it back.
    private func edit(_ work: @escaping (Engine) async throws -> String) {
        Task {
            await library.report {
                guard let engine = library.engine else { return }
                undo.append(try await work(engine))
                try await load(engine)
            }
        }
    }

    private func takeBack() {
        guard let last = undo.popLast() else { return }
        Task {
            await library.report {
                guard let engine = library.engine else { return }
                try await engine.restoreBracketEdits(last)
                try await load(engine)
            }
        }
    }
}

private struct BracketRow: View {
    let bracket: Bracket
    @Binding var isEditing: Bool
    /// The photos are in these brackets from now on.
    let change: ([[UInt64]]) -> Void
    @Environment(MergeModel.self) private var merger
    @Environment(Router.self) private var router

    /// The camera's clock, in no time zone.
    private var taken: String? {
        bracket.captured.flatMap { try? Date($0.prefix(19) + "Z", strategy: .iso8601) }.map {
            $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt))
        }
    }

    /// Sizes of equal brackets this one can be split into, the likely one first.
    private var parts: [Int] {
        let count = bracket.photos.count
        let sizes = (2..<max(count, 3)).filter { count % $0 == 0 && count / $0 > 1 }
        let likely = bracket.repeatsAfter.map(Int.init)
        return sizes.filter { $0 == likely } + sizes.filter { $0 != likely }
    }

    private func split(into size: Int) { change(stride(from: 0, to: bracket.photos.count, by: size).map { Array(bracket.photos[$0..<$0 + size]) }) }
    private func split(before place: Int) { change([Array(bracket.photos[..<place]), Array(bracket.photos[place...])]) }
    private func remove(_ photo: UInt64) { change([bracket.photos.filter { $0 != photo }]) }

    private var editMenu: some View {
        Menu {
            ForEach(parts, id: \.self) { size in
                Button("Split into \(bracket.photos.count / size) × \(size)", systemImage: "rectangle.split.2x1") { split(into: size) }
            }
            Button("Remove Photos or Split…", systemImage: "scissors") { isEditing = true }
            Button("Not a Bracket", systemImage: "xmark.rectangle", role: .destructive) { change([]) }
        } label: {
            Image(systemName: "ellipsis").frame(minWidth: 22, minHeight: 20)
        }
        .accessibilityLabel(Text("Edit \(bracket.name)"))
        .accessibilityIdentifier("bracket-edit")
    }

    private var frames: some View {
        HStack(spacing: 6) {
            ForEach(Array(bracket.photos.enumerated()), id: \.element) { place, photo in
                // (both parts need two photos to be a bracket)
                if isEditing, place > 1, place < bracket.photos.count - 1 {
                    Button("Split Here", systemImage: "scissors") { split(before: place) }
                        .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle)
                        .frame(minWidth: Design.row, minHeight: Design.row)
                        .accessibilityLabel(Text("Split before photo \(place + 1)"))
                        .accessibilityIdentifier("bracket-split")
                }
                BracketFrame(photo: photo, stops: bracket.stops.indices.contains(place) ? bracket.stops[place] : nil)
                    .overlay(alignment: .topTrailing) {
                        if isEditing {
                            Button("Remove from Bracket", systemImage: "minus.circle.fill") { remove(photo) }
                                .labelStyle(.iconOnly).font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, .red)
                                .frame(width: Design.row, height: Design.row).contentShape(.rect).buttonStyle(.plain)
                                .accessibilityIdentifier("bracket-remove")
                        }
                    }
                    .contextMenu {
                        if place > 1, place < bracket.photos.count - 1 { Button("Split Before This Photo", systemImage: "scissors") { split(before: place) } }
                        Button("Remove from Bracket", systemImage: "minus.circle", role: .destructive) { remove(photo) }
                    }
            }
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
                if isEditing {
                    Button("Done") { isEditing = false }.accessibilityIdentifier("bracket-done")
                } else {
                    editMenu
                }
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
                frames
            }
            .scrollIndicators(.hidden)
        }
        .padding()
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
    }
}

private struct BracketFrame: View {
    let photo: UInt64
    /// Brighter or darker than the middle one.
    let stops: Double?
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var image: CGImage?

    private var exposure: String? { stops.map { $0.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always(includingZero: false))) + " EV" } }

    var body: some View {
        Button { router.edit(photo) } label: {
            Color(.tertiarySystemBackground)
                .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                .frame(width: 132, height: 88)
                .overlay(alignment: .bottomLeading) {
                    if let exposure {
                        Text(verbatim: exposure).font(.caption2.monospacedDigit()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.65), in: .capsule).padding(4)
                    }
                }
                .clipShape(.rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(library.photos.first { $0.id == photo }?.name ?? String(localized: "Photo"))
        .accessibilityValue(exposure ?? "")
        .task(id: library.version(of: photo)) { image = try? await library.engine?.thumbnail(photo, longEdge: 320) }
    }
}
