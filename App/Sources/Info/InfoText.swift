import Foundation
import LightCraftBridge

/// A text field of the panel while it is edited. Mixed values stay as they are unless something is typed.
nonisolated struct InfoDraft: Equatable, Sendable {
    let field: InfoField
    var text: String

    init(_ field: InfoField) {
        self.field = field
        text = field.mixed ? "" : field.value
    }

    /// What to write to the photos; `nil`: nothing was changed.
    var change: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == (field.mixed ? "" : field.value) ? nil : trimmed
    }
}

/// A text whose words follow their number: `^[\(n) photo](inflect: true)` is `1 photo` and `2 photos`. Views do it themselves.
nonisolated func counted(_ text: String.LocalizationValue) -> String { String(AttributedString(localized: text).characters) }

nonisolated enum Keywords {
    /// `Travel|Alps` as `Travel › Alps`.
    static func shown(_ path: String) -> String { path.replacing("|", with: " › ") }

    /// Several at once, with commas between them. `›` and `>` go down a level, as `|` does.
    static func typed(_ text: String) -> [String] {
        text.split(separator: ",").map { keyword in
            keyword.split { "|›>".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "|")
        }
        .filter { !$0.isEmpty }
    }
}

/// `YYYY-MM-DDThh:mm:ss`, the camera's local time: read and written without a time zone.
nonisolated enum CaptureTime {
    private static let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().time(includingFractionalSeconds: false)

    /// The date whose GMT clock shows the camera's time.
    static func date(_ text: String) -> Date? { try? Date(String(text.prefix(19)), strategy: style) }
    static func text(_ date: Date) -> String { date.formatted(style) }
    static func shown(_ text: String) -> String {
        date(text)?.formatted(Date.FormatStyle(date: .long, time: .standard, timeZone: .gmt)) ?? text
    }
}
