import CoreGraphics
import Foundation
import Testing
@testable import LightCraftPad

struct FilterTests {
    @Test func everyChipCanBeTakenAwayAndTheUntouchedFilterHasNone() {
        let untouched: JSON = ["rating": 0, "ratingOp": "atLeast", "text": "", "album": nil, "deleted": false, "subfolders": false]
        #expect(FilterText.chips(untouched).isEmpty)
        let filter: JSON = [
            "rating": 3, "ratingOp": "exactly", "flags": ["pick"], "unlabeled": true, "jpegOnly": true, "edited": false, "missing": "gps", "keyword": "a|b",
            "camera": "X", "dateFrom": "2026-01-01", "ruleSet": ["match": "all", "rules": [["field": "edited", "op": "is", "value": true]]],
        ]
        let chips = FilterText.chips(filter)
        #expect(Set(chips.map(\.id)).isSuperset(of: ["rating", "flags", "labels", "kind", "edited", "missing", "keyword", "camera", "dates", "ruleSet"]))
        guard case .object(var left) = filter else { return }
        for chip in chips { left.merge(chip.clearing) { $1 } }
        #expect(FilterText.chips(.object(left)).isEmpty)
    }

    /// Rating 0 with "exactly" shows unrated photos: that is a filter too.
    @Test func exactlyNoStarsIsAFilter() {
        #expect(FilterText.chips(["rating": 0, "ratingOp": "exactly"]).count == 1)
    }
}

struct DayTitleTests {
    /// As the region writes them, and never a day off because of the time zone.
    @Test func datesFollowTheRegion() throws {
        let german = Locale(identifier: "en_DE"), american = Locale(identifier: "en_US")
        for key in ["2026-05-11", "2026-05", "2026-05-02/2026-05-11"] {
            let titles = try [german, american].map { try #require(DayTitle.text(key, locale: $0)) }
            #expect(titles.allSatisfy { $0.contains("May") && $0.contains("2026") }, "\(titles)")
            if key.count > 7 { #expect(titles.allSatisfy { $0.contains("11") } && titles[0] != titles[1], "\(titles)") }
        }
        #expect(DayTitle.text("2026") == "2026")
        #expect(DayTitle.text("") == nil && DayTitle.text("2026-13-01") == nil)
    }

    @Test func groupsKeepTheEnginesWordsWithoutADate() throws {
        let json = #"[{"key": "", "label": "Unknown Date", "start": 0, "count": 2}, {"key": "2026-05-11", "label": "x", "start": 2, "count": 1}]"#
        let groups = try JSONDecoder().decode([PhotoGroup].self, from: Data(json.utf8))
        #expect(groups[0].label == "Unknown Date")
        #expect(groups[1].label == DayTitle.text("2026-05-11"))
    }

}

struct RuleTests {
    @Test func rulesSurviveTheEditorUnchanged() {
        let json: JSON = [
            "match": "any",
            "rules": [
                ["field": "iso", "op": "between", "value": [100, 800]],
                ["group": ["match": "none", "rules": [["field": "captureDate", "op": "inLast", "value": ["n": 3, "unit": "days"]]]]],
            ],
        ]
        #expect(RuleSet(json).json == json)
    }

    @Test func foldersOnTheWayToTheLibraryAreLeftOut() {
        func folder(_ path: String, own: Int = 0, selectable: Bool = true, _ children: [LibraryFolder] = []) -> LibraryFolder {
            LibraryFolder(name: path, path: path, count: 1, children: children, own: own, selectable: selectable)
        }
        // (step by step: nested in one expression, the compiler gives up)
        let app: LibraryFolder = folder("/var/app", [folder("/var/app/a", own: 2), folder("/var/app/b", own: 1)])
        let tree: [LibraryFolder] = [folder("/", selectable: false, [folder("/var", [app])])]
        #expect(tree.shortened.map(\.path) == ["/var/app"])
        #expect(tree.shortened[0].children.map(\.path) == ["/var/app/a", "/var/app/b"])
    }
}

struct CullTests {
    @Test func burstsStayInOneBatch() {
        let photos: [(id: UInt64, taken: Double?)] = (0..<60).map { (at: Int) in
            let burst = at / 20, within = at % 20
            return (id: UInt64(at), taken: Double(burst * 1000 + within))
        }
        let batches = CullPlan.batches(photos.shuffled(), size: 12)
        #expect(batches.flatMap { $0 } == photos.map(\.id))
        for burst in 0..<3 { #expect(batches.filter { $0.contains { $0 / 20 == burst } }.count == 1) }
    }

    @Test func photosWithoutATimeAreNotOneBurst() {
        let batches = CullPlan.batches((0..<50).map { (id: UInt64($0), taken: nil) }, size: 12)
        #expect(batches.allSatisfy { $0.count <= 12 } && batches.flatMap { $0 }.count == 50)
    }

    @Test func sideBySideInWideAndStackedInTallWindows() {
        #expect(CullPlan.columns(for: 2, width: 1200, height: 700) == 2)
        #expect(CullPlan.columns(for: 2, width: 500, height: 1100) == 1)
    }

    @Test func aZoomedPhotoFollowsTheFingerAndStopsAtItsEdge() {
        let view = CGSize(width: 1000, height: 800)
        let fitted = LinkedZoom.fitted(aspect: 1.5, in: view)
        let zoom = LinkedZoom(scale: 4)
        let before = zoom.frame(fitted: fitted, in: view)
        let after = zoom.moved(by: CGSize(width: 50, height: -30), fitted: fitted, in: view).frame(fitted: fitted, in: view)
        #expect(abs(after.minX - before.minX - 50) < 0.01 && abs(after.minY - before.minY + 30) < 0.01)
        let end = zoom.moved(by: CGSize(width: 1e6, height: 1e6), fitted: fitted, in: view).frame(fitted: fitted, in: view)
        #expect(end.minX == 0 && end.minY == 0)
    }
}

struct PhotoActionTests {
    private func effects(_ target: PhotoTarget) -> [PhotoAction] { PhotoActions.sections(for: target).flatMap(\.actions) }

    /// A menu opened on a photo that is not selected must not change the selected ones.
    @Test func aMenuForOnePhotoNamesIt() {
        for action in effects(PhotoTarget(ids: [7], count: 1, active: 7, isStacked: true, canPaste: true, album: 1, albums: [(2, "B")])) {
            guard case .run(let calls) = action.effect, let first = calls.first else { continue }
            #expect(first.parameters["ids"] == [7] || first.parameters["photo"] == 7, "\(action.title)")
        }
    }

    @Test func onlyWhatIsNotInImmichCanBeSent() {
        func sends(_ canSend: Bool) -> [PhotoAction.Effect] { effects(PhotoTarget(ids: [3, 4], count: 2, active: 3, canSend: canSend)).map(\.effect).filter { $0 == .sendToImmich([3, 4]) } }
        #expect(sends(true).count == 1 && sends(false).isEmpty)
    }

    @Test func deletedPhotosAreOnlyRestoredOrRemoved() {
        #expect(effects(PhotoTarget(ids: nil, count: 3, active: 1, isDeleted: true)).count == 2)
    }
}

struct OwnFilesTests {
    @Test func onlyFilesInsideTheFolderAreDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let own = root.appending(path: "own"), other = root.appending(path: "own-too")
        for folder in [own, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appending(path: "a.jpg"))
        }
        let escape = own.path(percentEncoded: false) + "/../own-too/a.jpg"
        let held = root.appending(path: "held")
        let (files, failed) = OwnFiles.hold([own, other].map { $0.appending(path: "a.jpg").path(percentEncoded: false) } + [escape], in: own, at: held)
        #expect(files.count == 1 && failed == 0)
        #expect(!FileManager.default.fileExists(atPath: own.appending(path: "a.jpg").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: other.appending(path: "a.jpg").path(percentEncoded: false)))
        // (what lies there now is not written over)
        try Data([2]).write(to: own.appending(path: "a.jpg"))
        #expect(OwnFiles.putBack(files).count == 1)
        #expect(try Data(contentsOf: own.appending(path: "a.jpg")) == Data([2]))
        #expect(try Data(contentsOf: files[0].to) == Data([1]))
    }

    @Test func emptyingIsUndoneWithTheFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let own = root.appending(path: "own"), held = root.appending(path: "held"), file = own.appending(path: "a.jpg")
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        try Data([1]).write(to: file)
        func exists() -> Bool { FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) }
        let emptied = EmptiedFiles(own: own, held: held, time: .seconds(600))
        #expect(await emptied.take([file.path(percentEncoded: false)]) == 0)
        // (emptied once more, with the files kept)
        #expect(await emptied.take([]) == 0)
        #expect(await emptied.putBack() == 0)
        #expect(!exists())
        #expect(await emptied.putBack() == 0)
        #expect(exists())
        #expect(await emptied.takeAgain() == 0)
        #expect(!exists())
        #expect(await emptied.putBack() == 0)
        #expect(try Data(contentsOf: file) == Data([1]))

        let quick = EmptiedFiles(own: own, held: held, time: .milliseconds(50))
        #expect(await quick.take([file.path(percentEncoded: false)]) == 0)
        try await TestMedia.wait { (try? FileManager.default.contentsOfDirectory(atPath: held.path(percentEncoded: false)))?.isEmpty == true }
        #expect(await quick.putBack() == 0)
        #expect(!exists())
    }
}
