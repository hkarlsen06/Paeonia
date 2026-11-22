import UIKit

/// This iPhone's or iPad's battery, for the partner. Someone with both reports from both, and the
/// server keeps the iPhone's while it is current (`memberStatus:report_battery`).
enum OwnBatteryReading {
    /// Turns battery monitoring on, which iOS needs before it reports a level or posts changes.
    static func startMonitoring() {
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    /// Nil while iOS does not know the level, such as on the simulator.
    static func current(now: Date = Date()) -> OwnBatteryReport? {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        guard device.batteryLevel >= 0 else { return nil }
        return OwnBatteryReport(
            level: min(max(Int((device.batteryLevel * 100).rounded()), 0), 100),
            isCharging: device.batteryState == .charging || device.batteryState == .full,
            readAt: now,
            isPad: device.userInterfaceIdiom == .pad
        )
    }
}
