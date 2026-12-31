import Foundation

/// What the app runs on. An iPhone has an interface of its own, ``PhoneShell``; everything below the screens is the same.
nonisolated enum Device {
    /// (by its model, as `UIDevice` can only be asked on the main actor)
    static let isPhone: Bool = {
        #if targetEnvironment(simulator)
            let model = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #else
            var system = utsname()
            uname(&system)
            let model = withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        #endif
        return model.hasPrefix("iPhone")
    }()
    static var kind: String { isPhone ? "iPhone" : "iPad" }
}
