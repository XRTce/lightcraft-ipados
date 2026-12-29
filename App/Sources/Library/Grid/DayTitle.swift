import Foundation

/// Dates over photos, in the grid and while importing, as the person's language and region write them.
nonisolated enum DayTitle {
    /// `2026-09-18`, `2026-09`, `2026`, or the days `2026-09-01/2026-09-18`, as `library.groups` names them. `nil`: no date.
    static func text(_ key: String, locale: Locale = .autoupdatingCurrent) -> String? {
        // (the days are read as UTC, so they are written as UTC)
        switch key.count {
        case 4 where Int(key) != nil: return key
        case 7: return day(key + "-01")?.formatted(Date.FormatStyle(locale: locale, timeZone: .gmt).month(.wide).year())
        case 10: return day(key)?.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale, timeZone: .gmt))
        case 21:
            guard let first = day(String(key.prefix(10))), let last = day(String(key.suffix(10))), first < last else { return nil }
            return (first..<last).formatted(Date.IntervalFormatStyle(date: .long, time: .omitted, locale: locale, timeZone: .gmt))
        default: return nil
        }
    }

    private static func day(_ text: String) -> Date? { try? Date(text, strategy: .iso8601.year().month().day()) }
}
