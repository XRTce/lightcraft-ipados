import ImageCaptureCore
import ImageIO
import LightCraftBridge
import os

/// What the system finds on the USB port: cameras, phones, and cards and drives with photos.
final class USBCameraFinder: NSObject, CameraFinder {
    private let browser = ICDeviceBrowser()
    private var cameras: [ObjectIdentifier: USBCamera] = [:]
    private var found: ((any Camera) -> Void)?
    private var lost: ((any Camera) -> Void)?

    var access: CameraAccess {
        switch browser.contentsAuthorizationStatus {
        case .authorized: .allowed
        case .notDetermined: .unknown
        default: .denied
        }
    }

    func ask() async { _ = await browser.requestContentsAuthorization() }

    /// (the system pauses the browser itself while the app is in the background)
    func start(_ found: @escaping (any Camera) -> Void, _ lost: @escaping (any Camera) -> Void) {
        (self.found, self.lost) = (found, lost)
        let all = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        if let mask = ICDeviceTypeMask(rawValue: all) { browser.browsedDeviceTypeMask = mask }
        browser.delegate = self
        browser.start()
    }

    private func add(_ device: ICCameraDevice) {
        guard cameras[ObjectIdentifier(device)] == nil else { return }
        let camera = USBCamera(device)
        cameras[ObjectIdentifier(device)] = camera
        found?(camera)
    }

    private func remove(_ device: ObjectIdentifier) {
        guard let camera = cameras.removeValue(forKey: device) else { return }
        // (first, so a download that fails now is known to have lost its camera)
        lost?(camera)
        camera.disconnected()
    }

    nonisolated deinit {}
}

extension USBCameraFinder: ICDeviceBrowserDelegate {
    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        nonisolated(unsafe) let device = device
        onMain { if let camera = device as? ICCameraDevice { self.add(camera) } }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        let id = ObjectIdentifier(device)
        onMain { self.remove(id) }
    }
}

/// The framework does not promise which thread it calls on.
private nonisolated func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(work) }
}

final class USBCamera: NSObject, Camera {
    private let device: ICCameraDevice
    private var items: [ICCameraFile] = []
    private var listed: Set<ObjectIdentifier> = []
    private var added: (([CameraFile]) -> Void)?
    private var opening: CheckedContinuation<Void, any Error>?
    private var downloading: CheckedContinuation<Void, any Error>?

    init(_ device: ICCameraDevice) {
        self.device = device
        super.init()
        device.delegate = self
    }

    var name: String { device.name ?? String(localized: "Camera") }

    var isCard: Bool {
        let transport = device.transportType.map { ICDeviceTransport(rawValue: $0) }
        return transport == .transportTypeMassStorage || transport == .transportTypeExFAT
    }

    func open(_ added: @escaping ([CameraFile]) -> Void) async throws {
        (items, listed, self.added) = ([], [], added)
        // (otherwise a phone offers JPEG copies instead of its HEIC originals)
        if device.capabilities.contains(ICDeviceCapability.cameraDeviceSupportsHEIF.rawValue) { device.mediaPresentation = .originalAssets }
        try await withCheckedThrowingContinuation { done in
            opened(CancellationError())
            opening = done
            device.requestOpenSession()
        }
        // (what it did not announce one by one)
        list(device.mediaFiles ?? [])
    }

    private func list(_ new: [ICCameraItem]) {
        let files = new.compactMap { $0 as? ICCameraFile }.filter { canImport(name: $0.name ?? "") && listed.insert(ObjectIdentifier($0)).inserted }
        guard !files.isEmpty, let added else { return }
        let first = items.count
        items += files
        added(files.enumerated().map { index, item in
            CameraFile(
                id: first + index, name: item.name ?? "", folder: item.parentFolder?.name ?? "", bytes: UInt64(max(item.fileSize, 0)),
                taken: item.exifCreationDate ?? item.creationDate ?? item.modificationDate)
        })
    }

    func thumbnail(_ file: CameraFile) async -> CGImage? {
        guard items.indices.contains(file.id) else { return nil }
        let data = await withCheckedContinuation { (done: CheckedContinuation<Data?, Never>) in
            items[file.id].requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: 320]) { @Sendable data, _ in done.resume(returning: data) }
        }
        return await data.asyncPicture()
    }

    func url(of file: CameraFile) async -> URL? {
        guard isCard, items.indices.contains(file.id) else { return nil }
        return await withCheckedContinuation { done in
            items[file.id].requestSecurityScopedURL { @Sendable url, _ in done.resume(returning: url) }
        }
    }

    func download(_ file: CameraFile, to: URL) async throws {
        guard items.indices.contains(file.id) else { throw Problem(String(localized: "The camera no longer has it.")) }
        // (a video of some gigabytes takes minutes; its end is told by the completion, also when it was cancelled)
        let running = Running()
        try await withTaskCancellationHandler {
            try await request(items[file.id], to: to) { progress in running.set(progress) }
        } onCancel: {
            running.cancel()
        }
    }

    private func request(_ item: ICCameraFile, to: URL, _ started: (Progress?) -> Void) async throws {
        try await withCheckedThrowingContinuation { done in
            downloading = done
            let options: [ICDownloadOption: Any] = [
                .downloadsDirectoryURL: to.deletingLastPathComponent(), .saveAsFilename: to.lastPathComponent, .overwrite: true,
            ]
            started(
                item.requestDownload(options: options) { @Sendable [weak self] _, error in
                    onMain { self?.downloaded(error) }
                })
        }
    }

    private func downloaded(_ error: (any Error)?) {
        if let error { downloading?.resume(throwing: error) } else { downloading?.resume() }
        downloading = nil
    }

    private func opened(_ error: (any Error)?) {
        if let error { opening?.resume(throwing: error) } else { opening?.resume() }
        opening = nil
    }

    /// Nothing more comes from it: end what waits.
    func disconnected() {
        added = nil
        let gone = Problem(CameraDelivery.gone)
        opened(gone)
        downloaded(gone)
    }

    func close() {
        added = nil
        opened(CancellationError())
        device.requestCloseSession()
    }

    nonisolated deinit {}
}

/// A download that can be cancelled from anywhere, also before it has begun.
private nonisolated final class Running: Sendable {
    private struct State { var progress: Progress?, isCancelled = false }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    func set(_ progress: Progress?) {
        let isCancelled = state.withLockUnchecked { state in
            state.progress = progress
            return state.isCancelled
        }
        if isCancelled { progress?.cancel() }
    }

    func cancel() {
        let progress = state.withLockUnchecked { state in
            state.isCancelled = true
            return state.progress
        }
        progress?.cancel()
    }
}

private nonisolated extension Data? {
    /// Decoded away from the main actor.
    @concurrent func asyncPicture() async -> CGImage? {
        guard let self, let source = CGImageSourceCreateWithData(self as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension USBCamera: ICCameraDeviceDelegate {
    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        // (when it opened, the list of files is still to come)
        if let error { onMain { self.opened(error) } }
    }
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { onMain { self.opened(nil) } }
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
        nonisolated(unsafe) let items = items
        onMain { self.list(items) }
    }
    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    nonisolated func didRemove(_ device: ICDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
