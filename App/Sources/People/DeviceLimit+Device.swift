import LightCraftBridge
import UIKit

extension DeviceLimit {
    @MainActor static func now(_ wanted: Pace) -> Pace {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let heat = ProcessInfo.processInfo.thermalState
        return pace(
            wanted, hot: heat == .serious || heat == .critical, saving: ProcessInfo.processInfo.isLowPowerModeEnabled || heat == .fair,
            battery: device.batteryLevel < 0 ? nil : Double(device.batteryLevel), charging: device.batteryState == .charging || device.batteryState == .full)
    }
}
