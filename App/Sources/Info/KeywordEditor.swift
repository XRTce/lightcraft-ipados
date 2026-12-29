import LightCraftBridge
import SwiftUI

/// The photos' keywords: those all have, those only some have, and a field that suggests more.
struct KeywordEditor: View {
    let info: PhotoInfo
    let ids: [UInt64]
    @Environment(LibraryModel.self) private var library
    @State private var typed = ""
    @State private var suggestions: [String] = []
    @FocusState private var focused: Bool

    private struct Question: Equatable { let typed: String; let keywords: [InfoKeyword] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !info.keywords.isEmpty {
                FlowLayout(spacing: 6) { ForEach(info.keywords, id: \.path) { chip($0) } }
            }
            TextField("Add Keywords", text: $typed)
                .focused($focused)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit {
                    add(Keywords.typed(typed))
                    focused = true
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .accessibilityIdentifier("keyword-field")
                .accessibilityHint("Separate several with commas. Travel > Alps puts Alps inside Travel.")
            if !suggestions.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(suggestions, id: \.self) { keyword in
                        Button { add([keyword]) } label: {
                            Label(Keywords.shown(keyword), systemImage: "plus").keywordChip(.quaternary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                        .hoverEffect()
                        .accessibilityLabel("Add \(Keywords.shown(keyword))")
                    }
                }
            }
            KeywordSetBar(info: info, ids: ids)
        }
        .task(id: Question(typed: typed, keywords: info.keywords)) {
            // (not a question for every letter)
            if !typed.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let last = typed.split(separator: ",", omittingEmptySubsequences: false).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            let found = await library.ask(.suggestKeywords(last, for: ids), as: [String].self) ?? []
            if !Task.isCancelled { suggestions = found }
        }
    }

    private func chip(_ keyword: InfoKeyword) -> some View {
        let all = keyword.photos == info.count
        return Menu {
            if !all { Button("Add to All \(Int(info.count)) Photos", systemImage: "plus") { add([keyword.path]) } }
            Button("Remove", systemImage: "trash", role: .destructive) { library.run(.removeKeyword(keyword.path, from: ids)) }
        } label: {
            HStack(spacing: 4) {
                Text(Keywords.shown(keyword.path))
                if !all { Text("\(Int(keyword.photos))").foregroundStyle(Design.quiet).monospacedDigit() }
            }
            .keywordChip(all ? AnyShapeStyle(Color.accentColor.opacity(0.35)) : AnyShapeStyle(.quaternary))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .accessibilityLabel(Keywords.shown(keyword.path))
        .accessibilityValue(all ? Text("") : Text("On \(Int(keyword.photos)) of \(Int(info.count)) photos"))
    }

    private func add(_ keywords: [String]) {
        typed = ""
        if !keywords.isEmpty { library.run(.addKeywords(keywords, to: ids)) }
    }
}

extension View {
    /// Looks like a chip, 32 points high, and is touched on 44.
    func keywordChip(_ fill: some ShapeStyle) -> some View {
        font(.subheadline).lineLimit(1).padding(.horizontal, 12).frame(minHeight: 32).background(fill, in: .capsule).frame(minHeight: Design.row)
            .contentShape(.rect)
    }
}

/// Lines of views of different widths.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (places, height) = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? places.map(\.maxX).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, arrange(subviews, width: bounds.width).places) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (places: [CGRect], height: CGFloat) {
        var places: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += line
                line = 0
            }
            places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return (places, y + line)
    }
}
