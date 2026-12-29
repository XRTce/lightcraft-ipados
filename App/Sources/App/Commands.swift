import Foundation

/// JSON as the engine reads and writes it.
nonisolated enum JSON: Codable, Equatable, Sendable, ExpressibleByStringLiteral, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(stringLiteral value: String) { self = .string(value) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { $1 }) }
    init(nilLiteral: ()) { self = .null }
    init(_ value: String?) { self = value.map(JSON.string) ?? .null }
    init(_ value: Double) { self = .number(value) }
    init(_ value: Int) { self = .number(Double(value)) }
    init(_ value: UInt64) { self = .number(Double(value)) }
    init(_ value: Bool) { self = .bool(value) }
    init(_ ids: some Sequence<UInt64>) { self = .array(ids.map { .number(Double($0)) }) }
    init(_ texts: some Sequence<String>) { self = .array(texts.map(JSON.string)) }

    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        // (ids and counts must not become 21.0)
        case .number(let v): if let whole = Int64(exactly: v) { try c.encode(whole) } else { try c.encode(v) }
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    subscript(key: String) -> JSON { if case .object(let o) = self { o[key] ?? .null } else { .null } }
    var string: String? { if case .string(let v) = self { v } else { nil } }
    var double: Double? { if case .number(let v) = self { v } else { nil } }
    var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    var array: [JSON] { if case .array(let v) = self { v } else { [] } }
}

/// An engine command with its parameters (docs/control-protocol.md). Views use the names below and in the extensions
/// beside each feature (`extension Call` in a file named `…Commands.swift`); a bridge test checks that every id in
/// those files exists in the engine.
nonisolated struct Call: Sendable, Equatable {
    let id: String
    var parameters: [String: JSON] = [:]

    init(_ id: String, _ parameters: [String: JSON] = [:]) {
        self.id = id
        self.parameters = parameters
    }
}

nonisolated extension Call {
    static let undo = Call("edit.undo")
    static let redo = Call("edit.redo")
    /// Between these two, changes make one undo step. Views use ``LibraryModel/beginDrag()``.
    static let beginInteraction = Call("develop.beginInteraction")
    static let endInteraction = Call("develop.endInteraction")
    static let cancelInteraction = Call("develop.cancelInteraction")

    static let libraryState = Call("library.state")
    static let develop = Call("develop.get")

    enum SelectMode: String { case replace, add, toggle, range }
    static func select(_ ids: some Sequence<UInt64>, active: UInt64? = nil, mode: SelectMode = .replace) -> Call {
        var p: [String: JSON] = ["ids": JSON(ids), "mode": JSON(mode.rawValue)]
        if let active { p["active"] = JSON(active) }
        return Call("library.select", p)
    }
}
