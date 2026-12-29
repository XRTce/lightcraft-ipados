import Foundation
import Synchronization

/// What the person calls the colour labels, such as “Print” for blue. Menus ask for names from any thread.
nonisolated enum LabelNames {
    nonisolated struct Name: Decodable, Sendable { let label: String; let custom: String? }

    private static let own = Mutex<[String: String]>([:])

    static func set(_ names: [Name]) {
        let names = Dictionary(names.compactMap { name in name.custom.map { (name.label, $0) } }) { $1 }
        own.withLock { $0 = names }
    }

    static func own(_ label: String) -> String? { own.withLock { $0[label] } }
}
