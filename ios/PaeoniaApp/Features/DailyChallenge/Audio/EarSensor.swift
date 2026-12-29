import UIKit

/// Tells the playing voice message when the phone comes to the ear and when it is taken down. iOS turns the
/// screen off at the ear and back on by itself. The sensor is on only while a clip follows it, and a call runs
/// it on its own (`CallCenter.session`). A device without one, such as an iPad, never says anything.
final class EarSensor {
    static let shared = EarSensor()

    private var onMove: ((_ isNearEar: Bool) -> Void)?
    /// What iOS last said while the sensor was on. `proximityState` can go on saying "near" long after the
    /// sensor was turned off at the ear.
    private var isNearEar = false
    private var observers: [any NSObjectProtocol] = []

    private init() {
        observe(UIDevice.proximityStateDidChangeNotification) { sensor in
            guard !PaeoniaAudioSession.isCallActive else { return }
            sensor.moved(isNearEar: UIDevice.current.proximityState)
        }
        // The sensor says nothing while the app is away, and must not darken another app's screen.
        observe(UIApplication.didEnterBackgroundNotification) { $0.turn(on: false) }
        // Somebody looks at the screen again.
        observe(UIApplication.didBecomeActiveNotification) { $0.moved(isNearEar: $0.isNearEar) }
        // Posted before the call sets the sensor for itself. A clip at the ear pauses as if it was taken down,
        // because the call would move it to the speaker.
        observe(PaeoniaAudioSession.callWillTakeAudio) { sensor in
            sensor.onMove?(false)
            sensor.onMove = nil
            sensor.turn(on: false)
        }
    }

    func follow(_ onMove: @escaping (_ isNearEar: Bool) -> Void) {
        self.onMove = onMove
        refresh()
    }

    func stopFollowing() {
        onMove = nil
        refresh()
    }

    private func moved(isNearEar: Bool) {
        self.isNearEar = isNearEar
        onMove?(isNearEar)
        refresh()
    }

    /// A clip that ends at the ear leaves the sensor on until the phone is taken down. The screen would light
    /// up against the cheek, which could press something.
    private func refresh() {
        guard !PaeoniaAudioSession.isCallActive, !isNearEar else { return }
        turn(on: onMove != nil && UIApplication.shared.applicationState != .background)
    }

    private func turn(on isOn: Bool) {
        isNearEar = false
        guard UIDevice.current.isProximityMonitoringEnabled != isOn else { return }
        UIDevice.current.isProximityMonitoringEnabled = isOn
    }

    private func observe(_ name: Notification.Name, _ react: @escaping @MainActor (EarSensor) -> Void) {
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { react(self) }
            }
        }
        observers.append(observer)
    }
}
