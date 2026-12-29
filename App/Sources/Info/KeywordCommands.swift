import Foundation

/// The keyword list: what exists, how it is nested and exported.
nonisolated extension Call {
    static let keywordTree = Call("keyword.list")
    static func keywordInfo(_ keyword: String) -> Call { Call("keyword.info", ["keyword": JSON(keyword)]) }
    static func createKeyword(_ name: String, inside parent: String?) -> Call { Call("keyword.create", ["name": JSON(name), "parent": JSON(parent)]) }
    static func editKeyword(_ keyword: String, _ changes: [String: JSON]) -> Call {
        Call("keyword.edit", changes.merging(["keyword": JSON(keyword)]) { $1 })
    }
    static func moveKeywords(_ keywords: [String], into parent: String?) -> Call { Call("keyword.move", ["keywords": JSON(keywords), "parent": JSON(parent)]) }
    static func mergeKeywords(_ keywords: [String], into keyword: String) -> Call { Call("keyword.merge", ["from": JSON(keywords), "into": JSON(keyword)]) }
    /// Also from every photo, with the keywords inside them.
    static func deleteKeywords(_ keywords: [String]) -> Call { Call("keyword.delete", ["keywords": JSON(keywords)]) }
    static let removeUnusedKeywords = Call("keyword.purgeUnused")
    static func putNewKeywords(inside keyword: String?) -> Call { Call("keyword.setDefaultParent", ["keyword": JSON(keyword)]) }
    /// Answers with the list's text.
    static let exportKeywords = Call("keyword.export")
    static func importKeywords(_ text: String) -> Call { Call("keyword.import", ["text": JSON(text)]) }

    // MARK: Within reach

    static let keywordSets = Call("keyword.sets")
    static func useKeywordSet(_ name: String) -> Call { Call("keyword.useSet", ["name": JSON(name)]) }
    static let nextKeywordSet = Call("keyword.nextSet")
    static let previousKeywordSet = Call("keyword.previousSet")
    /// `replacing`: the set's name until now; `nil` for a new one.
    static func saveKeywordSet(_ name: String, _ keywords: [String], replacing old: String?) -> Call {
        var p: [String: JSON] = ["name": JSON(name), "keywords": JSON(keywords)]
        if let old { p["replace"] = JSON(old) } else { p["new"] = true }
        return Call("keyword.saveSet", p)
    }
    static func deleteKeywordSet(_ name: String) -> Call { Call("keyword.deleteSet", ["name": JSON(name)]) }
    /// `slot` 1 to 9: gives the photos that keyword of the set in use, or takes it from them when all have it.
    static func toggleKeyword(inSlot slot: Int, of ids: [UInt64]) -> Call { Call("keyword.toggleFromSet", ["index": JSON(slot), "ids": JSON(ids)]) }
    static func setKeywordShortcut(_ keywords: [String]) -> Call { Call("keyword.setShortcut", ["keywords": JSON(keywords)]) }
    static func toggleKeywordShortcut(of ids: [UInt64]) -> Call { Call("keyword.toggleShortcut", ["ids": JSON(ids)]) }
    static func showKeyword(_ keyword: String) -> Call { Call("library.filter", ["keyword": JSON(keyword)]) }
}
