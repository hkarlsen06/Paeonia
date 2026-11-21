import UIKit

/// This iPhone's battery, for the partner. An iPad reports nothing, because a person's battery means
/// their phone.
enum OwnBatteryReading {
    /// Turns battery monitoring on, which iOS needs before it reports a level or posts changes.
    static func startMonitoring() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    /// Nil on an iPad, and while iOS does not know the level, such as on the simulator.
    static func current(now: Date = Date()) -> OwnBatteryReport? {
        let device = UIDevice.current
        guard device.userInterfaceIdiom == .phone else { return nil }
        device.isBatteryMonitoringEnabled = true
        guard device.batteryLevel >= 0 else { return nil }
        return OwnBatteryReport(
            level: min(max(Int((device.batteryLevel * 100).rounded()), 0), 100),
            isCharging: device.batteryState == .charging || device.batteryState == .full,
            readAt: now
        )
    }
}
