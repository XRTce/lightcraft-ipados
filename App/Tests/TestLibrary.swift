import SwiftUI
import UIKit
@testable import LightCraftPad

/// Libraries on disk, waiting, and pictures of views.
extension TestMedia {
    /// A new library in a folder of its own, open.
    static func library() async throws -> (LibraryModel, URL) {
        let home = try folder("Home")
        let library = LibraryModel(folder: home.appending(path: "Library"))
        _ = try await library.opened()
        return (library, home)
    }

    static func wait(_ seconds: Double = 30, until condition: () -> Bool) async throws {
        let end = Date.now.addingTimeInterval(seconds)
        while !condition(), Date.now < end { try await Task.sleep(for: .milliseconds(20)) }
        guard condition() else { throw Problem("It did not happen in \(seconds) seconds.") }
    }

    /// `view` in a window of its own, as a picture for the test report.
    static func shot(_ view: some View, size: CGSize = CGSize(width: 744, height: 800)) async throws -> UIImage {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let scene else { throw Problem("The app has no window.") }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1))
        return UIGraphicsImageRenderer(size: size).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
    }
}
