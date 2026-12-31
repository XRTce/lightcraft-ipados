import UIKit

/// Where a photo is: here, in Immich, or both. And the questions about it.
extension SyncModel {
    private func original(_ id: UInt64) -> UInt64 { present[id]?.copyOf ?? id }
    private func isOnBoth(_ id: UInt64) -> Bool { photos[id]?.state == .there && !isFreed(id) }
    func canFree(_ ids: [UInt64]) -> Bool { isOn && ids.contains { isOnBoth(original($0)) } }
    func canDownload(_ ids: [UInt64]) -> Bool { isOn && ids.contains { isFreed(original($0)) } }

    // MARK: Deleting

    /// `chosen`: none for the selection. Without the sync there is only one place, and nothing to ask.
    func askWhere(_ chosen: [UInt64]) async -> (() async -> Void)? {
        guard isOn, let engine = library.engine, let ids = try? await engine.syncTargets(chosen), !ids.isEmpty else { return {} }
        // (of a photo that stays, a copy needs no question)
        let all = Set(ids), own = Array(Set(ids.map(original)).filter { all.contains($0) || present[$0] == nil }), both = own.filter(isOnBoth), cloud = own.filter(isFreed)
        if own.isEmpty { return {} }
        let there = own.filter { photos[$0]?.state == .there }, onlyHere = own.count - there.count
        let bytes = both.reduce(UInt64(0)) { $0 + (photos[$1]?.bytes ?? 0) }
        let mayTrash = !isMissing(Immich.rightToReplace)
        var says: [String] = []
        if onlyHere > 0 { says.append(counted("^[\(onlyHere) photo](inflect: true) not in Immich: deleted here means deleted.")) }
        if !cloud.isEmpty { says.append(counted("^[\(cloud.count) original](inflect: true) only in Immich.")) }
        if !both.isEmpty { says.append(String(localized: "“Free Up Space” deletes only the originals here. The photos stay in the library, with a small copy to edit.")) }
        if !there.isEmpty, !mayTrash { says.append(String(localized: "To delete in Immich too, sign in again in Settings, Sync, and let photos go to the trash there.")) }
        var choices: [Question.Choice] = []
        if !both.isEmpty { choices.append(.init(id: "free", title: String(localized: "Free Up Space (\(size(bytes)))"))) }
        choices.append(.init(id: "here", title: Device.isPhone ? String(localized: "Delete on iPhone") : String(localized: "Delete on iPad"), isDestructive: true))
        if !there.isEmpty, mayTrash { choices.append(.init(id: "both", title: Device.isPhone ? String(localized: "Delete on iPhone and in Immich") : String(localized: "Delete on iPad and in Immich"), isDestructive: true)) }
        switch await ask(Question(title: counted("Delete ^[\(ids.count) Photo](inflect: true)?"), text: says.joined(separator: "\n\n"), choices: choices)) {
        case "free":
            await freeAndTell(both)
            return nil
        case "here": return {}
        case "both":
            let before = Set((try? await engine.syncDeleted()) ?? [])
            return { [weak self] in
                guard let self, let now = try? await engine.syncDeleted() else { return }
                deleteThere(Set(now).subtracting(before).intersection(ids))
            }
        default: return nil
        }
    }

    /// Photos that were just deleted here go to Immich's trash with the next round.
    func deleteThere(_ ids: Set<UInt64>) {
        guard let store else { return }
        for id in Set(ids.map(original)) {
            // (of a photo that is still here, only a copy was deleted)
            let was: SyncedPhoto? = photos[id] ?? store.get("was", "\(id)")
            if present[id] != nil, !ids.contains(id) { continue }
            if let asset = was?.asset, was?.state == .there { try? store.set("toTrash", asset, id) } else { try? store.set("dropped", "\(id)", true) }
        }
        go()
    }

    // MARK: Freeing space

    func askToFree(_ ids: [UInt64]) async {
        let both = Array(Set(ids.map(original)).filter(isOnBoth))
        if both.isEmpty { return }
        let bytes = both.reduce(UInt64(0)) { $0 + (photos[$1]?.bytes ?? 0) }
        let question = Question(
            title: String(localized: "Free Up Space?"), text: String(localized: "They stay in Immich. Make sure your Immich is backed up: it then has the only copy."),
            choices: [.init(id: "free", title: String(localized: "Free Up Space (\(size(bytes)))"))])
        if await ask(question) == "free" { await freeAndTell(both) }
    }

    private func freeAndTell(_ ids: [UInt64]) async {
        guard !isFreeing else { return }
        isFreeing = true
        defer { isFreeing = false }
        library.notice = String(localized: "Freeing up space…")
        await library.report {
            let kept = try await self.free(ids), freed = ids.filter(self.isFreed)
            self.library.notice = String(localized: "\(size(freed.reduce(UInt64(0)) { $0 + (self.photos[$1]?.bytes ?? 0) })) free again")
            if !kept.isEmpty { self.library.failure = kept.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: "\n") }
        }
    }

    // MARK: Getting originals back

    func download(_ ids: [UInt64]) {
        let wanted = Set(ids.map(original)).filter { isFreed($0) && !loading.contains($0) }
        if wanted.isEmpty { return }
        loading.formUnion(wanted)
        Task {
            await library.report { try await self.bringBack(wanted.sorted()) }
            loading.subtract(wanted)
        }
    }

    /// The person works with the small copy at once, and with the original as soon as it is here. Not for photos that are only passed over, and
    /// quietly: without a network the small copy does.
    func openedPhoto(_ opened: UInt64) async {
        let id = original(opened)
        guard isOn, settings.loadsOpened != false, photos[id]?.state == .there, isFreed(id), !loading.contains(id), !(settings.onlyWiFi && servers.isCostly) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        if Task.isCancelled || loading.contains(id) { return }
        loading.insert(id)
        // (it goes on when the next photo is opened)
        Task {
            do { try await bringBack([id]) } catch { Self.log.info("original: \(String(describing: error), privacy: .public)") }
            loading.remove(id)
        }
    }

    // MARK: Asking

    struct Question {
        struct Choice { let id: String; let title: String; var isDestructive = false }
        let title: String, text: String, choices: [Choice]
    }

    /// Over whatever is open in the window in use, also a photo or the culling view. `nil`: cancelled.
    private func ask(_ question: Question) async -> String? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.compactMap(\.keyWindow).first(where: \.isKeyWindow) ?? scenes.first { $0.activationState == .foregroundActive }?.keyWindow
        guard var top = window?.rootViewController else { return nil }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        if top is UIAlertController { return nil }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: question.title, message: question.text.isEmpty ? nil : question.text, preferredStyle: .alert)
            for choice in question.choices {
                alert.addAction(UIAlertAction(title: choice.title, style: choice.isDestructive ? .destructive : .default) { _ in done.resume(returning: choice.id) })
            }
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in done.resume(returning: nil) })
            top.present(alert, animated: true)
        }
    }
}
