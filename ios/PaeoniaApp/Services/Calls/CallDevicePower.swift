import Foundation
import UIKit

/// The phone's heat, Low Power Mode and battery, which decide how much video a call sends
/// (`CallHeat`) and whether the call screen offers to turn the camera off.
nonisolated struct CallPowerState: Equatable, Sendable {
    /// Where iOS warns that the battery is low and offers Low Power Mode.
    static let lowBattery: Float = 0.2

    var thermalState: ProcessInfo.ThermalState
    var isLowPowerMode: Bool
    /// From 0 to 1, or nil when iOS does not know, such as on the simulator.
    var batteryLevel: Float?
    /// Plugged in, charging or full.
    var isPluggedIn: Bool

    var heat: CallHeat {
        CallHeat(thermalState, isLowPowerMode: isLowPowerMode)
    }

    /// The battery is at or under `lowBattery` and not charging.
    var isBatteryLow: Bool {
        guard let batteryLevel else { return false }
        return batteryLevel <= Self.lowBattery && !isPluggedIn
    }

    /// Why to offer a thermal or battery camera action, or nil. Critical heat comes first, because a phone at
    /// `critical` slows down and may stop the camera itself. At `serious` with both cameras running, offer to
    /// turn off the front camera; if system camera effects (Portrait, Center Stage or Studio Light) are active
    /// while warm or hot, hint about them. A reason the person dismissed stays away for the rest of the call.
    /// A low battery counts only once it fell low during the call (`batteryWasFine`), because someone who starts
    /// a video call on a low battery chose to.
    func cameraOffSuggestion(
        isCameraOn: Bool,
        isBothCamerasOn: Bool = false,
        hasHeatAddingEffects: Bool = false,
        dismissed: Set<CallCameraOffSuggestion>,
        batteryWasFine: Bool
    ) -> CallCameraOffSuggestion? {
        guard isCameraOn else { return nil }
        if heat == .hot, !dismissed.contains(.hot) {
            return .hot
        }
        if thermalState == .serious, isBothCamerasOn, !dismissed.contains(.warmDualCamera) {
            return .warmDualCamera
        }
        if thermalState == .serious || thermalState == .critical, hasHeatAddingEffects,
           !dismissed.contains(.cameraEffects) {
            return .cameraEffects
        }
        if isBatteryLow, batteryWasFine, !dismissed.contains(.lowBattery) {
            return .lowBattery
        }
        return nil
    }
}

/// Watches the phone's heat, Low Power Mode and battery during one call.
final class CallDevicePower {
    private(set) var state: CallPowerState
    /// The battery was above `CallPowerState.lowBattery`, or charging, at some moment of this call.
    private(set) var batteryWasFine: Bool
    private var observers: [any NSObjectProtocol] = []

    /// `onChange` runs on the main thread with each new state.
    init(onChange: @escaping @MainActor (CallPowerState) -> Void) {
        UIDevice.current.isBatteryMonitoringEnabled = true
        state = Self.read()
        batteryWasFine = !state.isBatteryLow
        observers = [
            ProcessInfo.thermalStateDidChangeNotification,
            Notification.Name.NSProcessInfoPowerStateDidChange,
            UIDevice.batteryLevelDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
        ].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let state = Self.read()
                    guard state != self.state else { return }
                    self.state = state
                    if !state.isBatteryLow { self.batteryWasFine = true }
                    onChange(state)
                }
            }
        }
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        // Battery monitoring stays on, because `MemberStatusReporter` watches the battery too.
    }

    private static func read() -> CallPowerState {
        let device = UIDevice.current
        let info = ProcessInfo.processInfo
        return CallPowerState(
            thermalState: info.thermalState,
            isLowPowerMode: info.isLowPowerModeEnabled,
            batteryLevel: device.batteryLevel < 0 ? nil : device.batteryLevel,
            isPluggedIn: device.batteryState == .charging || device.batteryState == .full
        )
    }
}
