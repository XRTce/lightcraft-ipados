import Foundation

/// A field smart albums and filters can test (`album.ruleFields`).
nonisolated struct RuleField: Decodable, Identifiable, Equatable, Sendable {
    nonisolated struct Operator: Decodable, Identifiable, Equatable, Sendable {
        let op: String
        let label: String
        var id: String { op }
    }

    let field: String
    let label: String
    let kind: String
    /// Its submenu; `nil`: none.
    let group: String?
    let ops: [Operator]
    let choices: [String]?
    let choiceLabels: [String: String]?
    var id: String { field }

    /// Something the engine accepts, or an empty text for the person to fill in.
    func startValue(for op: String) -> JSON {
        switch kind {
        case "bool": return true
        case "choice": return JSON(choices?.first)
        case "number" where field == "shutterSpeed": return op == "between" ? ["1/250", "1/60"] : "1/125"
        case "number": return op == "between" ? [0, 5] : 3
        case "date":
            let today = Date.now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
            return switch op {
            case "between": [JSON(today), JSON(today)]
            case "inLast", "notInLast": ["n": 30, "unit": "days"]
            case "isEmpty": .null
            default: JSON(today)
            }
        case "area": return ["south": 0, "west": 0, "north": 10, "east": 10]
        case "circle": return ["lat": 0, "lon": 0, "radius": 1000]
        case "album": return .null
        default: return op == "isEmpty" || op == "isNotEmpty" ? .null : ""
        }
    }
}

/// `{match, rules}` as the engine reads it, with identities for editing.
nonisolated struct RuleSet: Equatable, Sendable {
    struct Rule: Identifiable, Equatable, Sendable {
        let id = UUID()
        var field = ""
        var op = ""
        var value = JSON.null
        /// Rules of its own instead of a field.
        var group: RuleSet?
    }

    /// `all`, `any` or `none`.
    var match = "all"
    var rules: [Rule] = []

    init(match: String = "all", rules: [Rule] = []) { (self.match, self.rules) = (match, rules) }

    init(_ json: JSON) {
        match = json["match"].string ?? "all"
        rules = json["rules"].array.map {
            if case .object = $0["group"] { return Rule(group: RuleSet($0["group"])) }
            return Rule(field: $0["field"].string ?? "", op: $0["op"].string ?? "", value: $0["value"])
        }
    }

    var json: JSON {
        let rules = rules.map { rule -> JSON in
            if let group = rule.group { return ["group": group.json] }
            return ["field": JSON(rule.field), "op": JSON(rule.op), "value": rule.value]
        }
        return ["match": JSON(match), "rules": .array(rules)]
    }

    static func first(_ field: RuleField) -> Rule {
        let op = field.ops.first?.op ?? "is"
        return Rule(field: field.field, op: op, value: field.startValue(for: op))
    }
}

nonisolated extension [LibraryFolder] {
    /// Without the levels that say nothing: disks and folders that only hold one other folder, such as the long way to
    /// the app's own documents.
    var shortened: [LibraryFolder] {
        flatMap { folder -> [LibraryFolder] in
            if !folder.selectable { return folder.children.shortened }
            if folder.own == 0, folder.children.count == 1 { return folder.children.shortened }
            return [
                LibraryFolder(
                    name: folder.name, path: folder.path, count: folder.count, children: folder.children.shortened, own: folder.own, selectable: true,
                    label: folder.label)
            ]
        }
    }
}
