import Foundation

/// An error that is told in our own words.
nonisolated struct Problem: LocalizedError, Equatable, Sendable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
