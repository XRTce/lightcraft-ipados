import LightCraftBridge

/// What culling sets on a photo.
nonisolated struct GridPhotoMarks: Equatable, Sendable {
    var id: UInt64
    var rating: Int
    var flag: String
    var label: String?

    init(_ photo: GridPhoto) {
        id = photo.id
        rating = Int(photo.rating)
        flag = photo.flag == .pick ? "pick" : photo.flag == .reject ? "reject" : "none"
        label = photo.label
    }
}
