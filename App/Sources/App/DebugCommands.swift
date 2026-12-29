import Foundation

nonisolated extension Call {
    /// Where pictures are rendered and why, without waiting for the device.
    static let gpuState = Call("app.gpu", ["wait": false])
}
