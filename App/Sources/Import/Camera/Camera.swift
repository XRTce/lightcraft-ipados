import CoreGraphics
import Foundation
import LightCraftBridge
import Observation

/// A photo or video on a connected card or camera.
nonisolated struct CameraFile: Identifiable, Equatable, Sendable {
    /// Its place in the order the camera listed them.
    let id: Int
    let name: String
    /// On the camera.
    let folder: String
    let bytes: UInt64
    let taken: Date?

    /// As the engine compares it with the library.
    var listed: ListedFile { ListedFile(path: folder.isEmpty ? name : "\(folder)/\(name)", bytes: bytes, taken: taken.map(Self.civil)) }

    /// Cameras know no time zone: the time on their clock.
    private static func civil(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false))
    }
}

/// A connected card or camera. The app's is ``USBCamera``; tests have their own.
protocol Camera: AnyObject {
    var name: String { get }
    /// A card or drive with photos, rather than a camera.
    var isCard: Bool { get }
    /// Connect. `added` gets its files as they are found, and new shots for as long as it stays open. Returns when all that
    /// was on it is listed.
    func open(_ added: @escaping ([CameraFile]) -> Void) async throws
    /// Small and quick, from what the camera or the file has ready.
    func thumbnail(_ file: CameraFile) async -> CGImage?
    /// Where the file can be read without copying it first; `nil`: it has to be downloaded.
    func url(of file: CameraFile) async -> URL?
    /// Throws when the camera is unplugged meanwhile, and gives up when its task is cancelled.
    func download(_ file: CameraFile, to: URL) async throws
    func close()
}

extension Camera {
    var symbol: String { isCard ? "sdcard" : "camera" }
}

enum CameraAccess { case unknown, allowed, denied }

protocol CameraFinder: AnyObject {
    var access: CameraAccess { get }
    /// Ask the person, once.
    func ask() async
    /// Look for cards and cameras for as long as the app runs.
    func start(_ found: @escaping (any Camera) -> Void, _ lost: @escaping (any Camera) -> Void)
}

/// The cards and cameras that are plugged in now.
@Observable
final class ConnectedCameras {
    private(set) var access = CameraAccess.unknown
    private(set) var all: [any Camera] = []
    /// Plugged in, and the person has not said yet what to do with it.
    private(set) var news: (any Camera)?
    @ObservationIgnored var found: ((any Camera) -> Void)?
    @ObservationIgnored var lost: ((any Camera) -> Void)?
    private let finder: any CameraFinder
    private var isLooking = false

    init(finder: any CameraFinder) { self.finder = finder }

    func has(_ camera: any Camera) -> Bool { all.contains { $0 === camera } }

    /// Look for them if that was allowed before. Never asks.
    func look() {
        access = finder.access
        guard access == .allowed, !isLooking else { return }
        isLooking = true
        finder.start { [weak self] camera in
            guard let self, !has(camera) else { return }
            all.append(camera)
            news = camera
            found?(camera)
        } _: { [weak self] camera in
            guard let self else { return }
            all.removeAll { $0 === camera }
            if news === camera { news = nil }
            lost?(camera)
        }
    }

    func ask() async {
        if finder.access == .unknown { await finder.ask() }
        look()
    }

    func answered() { news = nil }

    nonisolated deinit {}
}

/// So many at once, the others in turn; one whose task is cancelled meanwhile gives up its turn.
final class Turns {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    func take<T>(_ work: () async -> T?) async -> T? {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
        return Task.isCancelled ? nil : await work()
    }

    nonisolated deinit {}
}
