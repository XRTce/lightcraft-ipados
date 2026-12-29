import SwiftUI

/// The app's few own colours and sizes (DESIGN.md). Everything else is the system's.
enum Design {
    /// Around a photo: neutral, so colours are judged right.
    static let surround = Color(white: 0.09)
    static let panel = Color(white: 0.13)
    static let raised = Color(white: 0.22)
    /// On something filled with the accent colour: that is dark by day and bright on dark, so white is not always readable.
    static let onAccent = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .black : .white })
    /// Text that matters less. The system's secondary is too pale for small text (WCAG asks for 4.5 to 1).
    static let quiet = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.72) : UIColor(white: 0, alpha: 0.64) })
    /// Between a panel's edge and its contents.
    static let margin = 16.0
    /// Rows and targets are never lower than a finger needs.
    static let row = 44.0
}

extension View {
    /// The background of a button that is one of several to choose from.
    func choice(_ isOn: Bool) -> some View {
        frame(maxWidth: .infinity, minHeight: Design.row)
            .foregroundStyle(isOn ? Design.onAccent : .primary)
            .background(isOn ? Color.accentColor : Design.raised, in: .rect(cornerRadius: 10))
    }

    /// The label of a button that is one of several beside each other: as many lines as it needs.
    func choiceText() -> some View { font(.subheadline).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center).padding(.horizontal, 6).padding(.vertical, 4) }
}

extension Text {
    /// A small mark on a photo.
    func badge() -> some View {
        font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4).background(.thinMaterial, in: .capsule).padding(8)
    }
}

/// A panel section that folds, with room for buttons in its header.
struct PanelSection<Content: View, Accessory: View>: View {
    let title: String
    @AppStorage private var isOpen: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let accessory: () -> Accessory

    /// `id` remembers whether it is open.
    init(
        _ title: String, id: String, isOpen: Bool = false, @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }
    ) {
        self.title = title
        _isOpen = AppStorage(wrappedValue: isOpen, "panel.\(id)")
        self.content = content
        self.accessory = accessory
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { withAnimation(.snappy) { isOpen.toggle() } } label: {
                    HStack {
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0))
                        Text(title).font(.headline)
                        Spacer()
                    }
                    .frame(minHeight: Design.row)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
                accessory()
            }
            if isOpen { content().padding(.bottom, 12) }
        }
        .padding(.horizontal, Design.margin)
    }
}
