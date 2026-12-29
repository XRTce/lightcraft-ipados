import CoreGraphics
import Foundation

nonisolated extension Call {
    static let faceModels = Call("faces.models.list")
    /// Only after the person has seen the model's terms and accepted them.
    static func downloadFaceModel(_ id: String) -> Call { Call("faces.models.download", ["id": JSON(id), "acknowledged": true]) }
    static let faceDownloads = Call("faces.models.downloads")
    static func cancelFaceDownload(_ id: String) -> Call { Call("faces.models.downloadCancel", ["id": JSON(id)]) }
    static func useFaceModel(_ id: String) -> Call { Call("faces.models.select", ["id": JSON(id)]) }
    /// What a model file is, and its terms. Installs nothing.
    static func inspectFaceModel(_ path: String) -> Call { Call("faces.models.inspect", ["path": JSON(path)]) }
    /// Only after the person has seen the model's terms and accepted them. Tries the model before it is used.
    static func installFaceModel(_ path: String) -> Call { Call("faces.models.install", ["path": JSON(path), "acknowledged": true]) }
    static func removeFaceModel(_ id: String) -> Call { Call("faces.models.remove", ["id": JSON(id)]) }
    static func recognizeFaces(_ on: Bool) -> Call { Call("faces.enable", ["enabled": JSON(on)]) }
    /// Reports how far the scan is, and does none of it.
    static let faceProgress = Call("faces.index", ["budgetMs": 0])

    static let unnamedFaces = Call("faces.unnamed", ["limit": 300, "wait": false])
    static func faces(of person: String) -> Call { Call("faces.person", ["name": JSON(person)]) }
    static func name(_ faces: [Face], _ name: String?) -> Call {
        Call("faces.nameFaces", ["faces": .array(faces.map { ["photo": JSON($0.photo), "index": JSON($0.index)] }), "name": JSON(name)])
    }
    static func renamePerson(_ name: String, to new: String, merge: Bool) -> Call {
        Call("faces.renamePerson", ["from": JSON(name), "to": JSON(new), "merge": JSON(merge)])
    }
    static func showPerson(_ name: String) -> Call { Call("library.filter", ["person": JSON(name)]) }

    // MARK: One photo's faces

    /// As one undo step. Faces with a name or from a file stay.
    static func findFaces(in ids: [UInt64]) -> Call { Call("faces.detect", ["ids": JSON(ids)]) }
    static func suggestNames(in photo: UInt64) -> Call { Call("faces.suggest", ["ids": JSON([photo])]) }
    static func nameFace(_ index: Int, in photo: UInt64, _ name: String?) -> Call {
        Call("faces.setName", ["id": JSON(photo), "index": JSON(index), "name": JSON(name)])
    }
    static func moveFace(_ index: Int, in photo: UInt64, to rect: CGRect) -> Call {
        let r: JSON = ["x0": JSON(Double(rect.minX)), "y0": JSON(Double(rect.minY)), "x1": JSON(Double(rect.maxX)), "y1": JSON(Double(rect.maxY))]
        return Call("photo.setRegion", ["id": JSON(photo), "index": JSON(index), "rect": r])
    }
    static func removeFace(_ index: Int, in photo: UInt64) -> Call { Call("photo.removeRegion", ["id": JSON(photo), "index": JSON(index)]) }
}
