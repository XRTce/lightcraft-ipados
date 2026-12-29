import LightCraftBridge
import SwiftUI

/// What stands above the sliders: the histogram, or one of the engine's scopes.
nonisolated enum ScopeChoice: String, CaseIterable, Identifiable, Sendable {
    case histogram, waveform, parade, vectorscope, lab

    var id: String { rawValue }
    var kind: ScopeKind? {
        switch self {
        case .histogram: nil
        case .waveform: .waveform
        case .parade: .parade
        case .vectorscope: .vectorscope
        case .lab: .lab
        }
    }
    var title: String {
        switch self {
        case .histogram: String(localized: "Histogram")
        case .waveform: String(localized: "Waveform")
        case .parade: String(localized: "RGB Parade")
        case .vectorscope: String(localized: "Vectorscope")
        case .lab: String(localized: "Lab Histogram")
        }
    }
    var symbol: String {
        switch self {
        case .histogram: "chart.bar.fill"
        case .waveform: "waveform.path"
        case .parade: "square.split.3x1"
        case .vectorscope: "circle.hexagongrid"
        case .lab: "square.split.1x2"
        }
    }
    /// How much taller than the histogram it has to be to be read.
    var stretch: Double {
        switch self {
        case .histogram: 1
        case .waveform, .parade, .lab: 1.4
        case .vectorscope: 2
        }
    }
}

/// The histogram with a menu that changes it to a scope.
struct ScopePanel: View {
    let editor: EditorModel
    let develop: Develop
    var height = 92.0
    @AppStorage("edit.scope") private var choice = ScopeChoice.histogram

    var body: some View {
        VStack(spacing: 0) {
            if let kind = choice.kind {
                ScopeView(editor: editor, choice: choice, kind: kind).frame(height: height * choice.stretch)
            } else {
                HistogramView(editor: editor, develop: develop, height: height)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Menu {
                Picker("Show", selection: $choice) { ForEach(ScopeChoice.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) } }
            } label: {
                Image(systemName: "ellipsis").font(.footnote).foregroundStyle(Design.quiet).frame(width: Design.row, height: Design.row).contentShape(.rect)
            }
            .hoverEffect()
            .help("Histogram and Scopes")
            .accessibilityLabel("Histogram and Scopes")
            .accessibilityValue(choice.title)
            .accessibilityIdentifier("scope-menu")
        }
    }
}

private struct ScopeView: View {
    let editor: EditorModel
    let choice: ScopeChoice
    let kind: ScopeKind
    @State private var scope: (picture: CGImage, skin: Float?)?
    private static let marks = vectorscopeMarks()

    /// The histogram comes with every new picture of the photo, so it says when to measure again.
    private struct Key: Equatable { let photo: UInt64?; let kind: ScopeKind; let histogram: [Float]; let isDragging: Bool }

    var body: some View {
        ZStack {
            if let scope { Image(decorative: scope.picture, scale: 1).resizable().interpolation(.medium) }
            Canvas(rendersAsynchronously: false) { context, size in lines(context, size) }
        }
        .aspectRatio(choice == .vectorscope ? 1 : nil, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 6))
        .accessibilityElement()
        .accessibilityLabel(choice.title)
        .accessibilityValue(skin ?? "")
        .accessibilityIdentifier("scope-\(choice.rawValue)")
        .overlay(alignment: .topLeading) { if let skin { Text(skin).font(.caption).foregroundStyle(Design.quiet).padding(6).accessibilityHidden(true) } }
        .task(id: Key(photo: editor.photo, kind: kind, histogram: editor.histogram, isDragging: editor.library.isDragging)) { await measure() }
    }

    private var skin: String? {
        guard choice == .vectorscope, let share = scope?.skin else { return nil }
        return String(localized: "Skin tones: \(Double(share).formatted(.percent.precision(.fractionLength(0))))")
    }

    private func measure() async {
        guard let photo = editor.photo, let engine = editor.library.engine else { return }
        if let new = try? await engine.scope(of: photo, kind, draft: editor.library.isDragging, proof: editor.proof), !Task.isCancelled { scope = new }
    }

    private func lines(_ context: GraphicsContext, _ size: CGSize) {
        let faint = GraphicsContext.Shading.color(.white.opacity(0.18))
        switch choice {
        case .histogram: break
        case .waveform, .parade:
            for part in [0.25, 0.5, 0.75] {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: part * size.height)); $0.addLine(to: CGPoint(x: size.width, y: part * size.height)) }, with: faint)
            }
        case .lab:
            for part in [1.0 / 3, 2.0 / 3] {
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: part * size.height)); $0.addLine(to: CGPoint(x: size.width, y: part * size.height)) }, with: faint)
            }
        case .vectorscope:
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            context.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)), with: faint)
            context.stroke(Path { $0.move(to: CGPoint(x: middle.x, y: 0)); $0.addLine(to: CGPoint(x: middle.x, y: size.height)) }, with: faint)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: middle.y)); $0.addLine(to: CGPoint(x: size.width, y: middle.y)) }, with: faint)
            func at(_ x: Float, _ y: Float) -> CGPoint { CGPoint(x: Double(x) * size.width, y: Double(y) * size.height) }
            let colors: [Color] = [.red, .yellow, .green, .cyan, .blue, .pink], targets = Self.marks.targets
            for (index, color) in colors.enumerated() where targets.count > index * 2 + 1 {
                let point = at(targets[index * 2], targets[index * 2 + 1])
                context.stroke(Path(CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(color), lineWidth: 1.5)
            }
            if Self.marks.skin.count == 2 {
                context.stroke(Path { $0.move(to: middle); $0.addLine(to: at(Self.marks.skin[0], Self.marks.skin[1])) }, with: .color(.orange.opacity(0.8)))
            }
        }
    }
}
