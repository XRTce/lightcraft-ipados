import SwiftUI

/// When the photos on screen were taken, as bars: years, then the months of a year, then its days. A tap filters by it.
struct DateTimeline: View {
    @Environment(LibraryModel.self) private var library
    @State private var bars: [Bar] = []
    @State private var undated = 0

    nonisolated struct Bar: Identifiable, Equatable, Sendable {
        /// `2026`, `2026-04` or `2026-04-12`, as the filter takes it.
        var date: String
        var count: Int
        var id: String { date }
    }

    private nonisolated struct Histogram: Decodable, Sendable { let counts: [String: Int]; let undated: Int }
    private struct Shown: Equatable { var filter: JSON; var source: JSON; var count: Int }

    /// The bars below a date: `nil` shows years. A day has nothing below it.
    nonisolated static func step(below date: String?) -> String {
        switch date?.count {
        case nil: "year"
        case 4: "month"
        default: "day"
        }
    }

    /// The longer dates that hold `date`: `2026-04-12` is in `2026` and `2026-04`.
    nonisolated static func parents(of date: String?) -> [String] {
        guard let date else { return [] }
        return [4, 7].filter { $0 < date.count }.map { String(date.prefix($0)) }
    }

    nonisolated static func title(_ date: String, short: Bool = false) -> String {
        guard date.count > 4, let day = DayField.date(date.count == 7 ? date + "-01" : date) else { return date }
        if date.count == 7 { return day.formatted(short ? .dateTime.month(.abbreviated) : .dateTime.month(.wide).year()) }
        return day.formatted(short ? .dateTime.day() : .dateTime.day().month(.wide).year())
    }

    var body: some View {
        let date = library.state.filter["date"].string
        VStack(alignment: .leading, spacing: 4) {
            if let date {
                HStack(spacing: 4) {
                    Button("All Dates") { choose(nil) }.accessibilityIdentifier("timeline-all")
                    ForEach(Self.parents(of: date), id: \.self) { parent in
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        Button(Self.title(parent)) { choose(parent) }
                    }
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    Text(Self.title(date)).fontWeight(.semibold)
                }
                .font(.subheadline)
                .frame(minHeight: 36)
            }
            let highest = max(bars.map(\.count).max() ?? 1, 1)
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(bars) { bar in
                        Button { choose(bar.date) } label: {
                            VStack(spacing: 3) {
                                Spacer(minLength: 0)
                                Text(bar.count, format: .number.notation(.compactName)).font(.caption2).foregroundStyle(Design.quiet)
                                RoundedRectangle(cornerRadius: 3).fill(.tint).frame(height: max(3, 56 * Double(bar.count) / Double(highest)))
                                Text(Self.title(bar.date, short: true)).font(.caption2)
                            }
                            .lineLimit(1)
                            .frame(width: Design.row, height: 104)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.title(bar.date))
                        .accessibilityValue(counted("^[\(bar.count) photo](inflect: true)"))
                        .accessibilityIdentifier("timeline-\(bar.date)")
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            .scrollIndicators(.hidden)
            if undated > 0 { Text("Without a date: ^[\(undated) photo](inflect: true)").font(.footnote).foregroundStyle(Design.quiet) }
        }
        .buttonStyle(.borderless)
        .task(id: Shown(filter: library.state.filter, source: library.state.source, count: library.state.visibleCount)) { await read(date) }
    }

    private func read(_ date: String?) async {
        guard let found: Histogram = await library.ask(.dateHistogram(by: Self.step(below: date))), !Task.isCancelled else { return }
        bars = found.counts.map { Bar(date: $0, count: $1) }.sorted { $0.date < $1.date }
        undated = found.undated
    }

    private func choose(_ date: String?) { library.run(.filter(["date": JSON(date)])) }
}
