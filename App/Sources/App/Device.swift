import UIKit

/// iPhone and iPad are one app with one library and one engine. The iPhone has an interface of its own (`Phone/`).
enum Device {
    static let isPhone = UIDevice.current.userInterfaceIdiom == .phone
    /// How other devices know it, see ``SyncDevice/kind``.
    static var kind: String { isPhone ? "iPhone" : "iPad" }
}
