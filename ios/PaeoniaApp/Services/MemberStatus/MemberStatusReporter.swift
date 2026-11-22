import CoreLocation
import UIKit

/// Sends this phone's battery and the weather where it is to the partner (`MemberStatusGateway`),
/// as often as `MemberStatusReportPolicy` allows, one report of each kind at a time. A report that
/// fails is dropped, and the next wake sends a fresh one.
///
/// The weather goes only while the local `LocationVisibilitySnapshot` says this person shares their
/// location and has not paused it. The server checks the same.
@MainActor
final class MemberStatusReporter {
    static let shared = MemberStatusReporter()

    /// A stored position older than this says too little about where the phone is now.
    static let freshPositionAge: TimeInterval = 30 * 60

    private lazy var gateway: any MemberStatusGateway = LiveMemberStatusGateway.make()
    private var lastBattery: MemberStatusReportPolicy.SentBattery?
    private var lastWeather: MemberStatusReportPolicy.WeatherLookup?
    private var isSendingBattery = false
    private var isSendingWeather = false
    private var batteryObservers: [any NSObjectProtocol] = []

    /// While the app is open, a change of level or charging is reported when the policy allows.
    func watchBattery() {
        guard batteryObservers.isEmpty else { return }
        OwnBatteryReading.startMonitoring()
        batteryObservers = [UIDevice.batteryLevelDidChangeNotification, UIDevice.batteryStateDidChangeNotification]
            .map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                    Task { @MainActor in await MemberStatusReporter.shared.reportBattery() }
                }
            }
    }

    /// `force` sends even when the policy would wait, such as right after "Share my battery" is turned on.
    func reportBattery(force: Bool = false) async {
        guard !isSendingBattery, let report = OwnBatteryReading.current(),
              force || MemberStatusReportPolicy.sendsBattery(report, after: lastBattery)
        else {
            return
        }
        isSendingBattery = true
        let backgroundTask = BackgroundTaskToken(name: "Battery report")
        defer {
            isSendingBattery = false
            backgroundTask.end()
        }
        do {
            try await gateway.reportBattery(report)
            lastBattery = MemberStatusReportPolicy.SentBattery(
                level: report.level, isCharging: report.isCharging, at: report.readAt
            )
        } catch {
            // The next wake sends a fresh reading.
        }
    }

    /// The battery, and the weather at the last position this phone stored, when it is recent. The
    /// app's foreground pass calls it after it refreshed the position.
    func reportFromForeground(ownerUserID: UUID, coupleID: UUID) async {
        async let battery: Void = reportBattery()
        let store = SwiftDataOwnLocationSnapshotRepository(container: PaeoniaLocalStore.shared.container)
        if let own = try? await store.load(ownerUserID: ownerUserID, coupleID: coupleID),
           Date().timeIntervalSince(own.location.capturedAt) <= Self.freshPositionAge {
            await reportWeather(at: own.location, ownerUserID: ownerUserID, coupleID: coupleID)
        }
        await battery
    }

    /// The battery, and the weather at a position the phone just sent while Paeonia was closed.
    func reportAfterSentFix(_ location: LocationPoint, ownerUserID: UUID, coupleID: UUID) async {
        async let battery: Void = reportBattery()
        await reportWeather(at: location, ownerUserID: ownerUserID, coupleID: coupleID)
        await battery
    }

    private func reportWeather(at point: LocationPoint, ownerUserID: UUID, coupleID: UUID) async {
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        let now = Date()
        guard !isSendingWeather,
              MemberStatusReportPolicy.looksUpWeather(at: location, now: now, after: lastWeather),
              await sharesLocationNow(ownerUserID: ownerUserID, coupleID: coupleID, now: now)
        else {
            return
        }
        isSendingWeather = true
        let backgroundTask = BackgroundTaskToken(name: "Weather report")
        defer {
            isSendingWeather = false
            backgroundTask.end()
        }
        do {
            let report = try await OwnWeatherLookup.current(at: location)
            // Sharing may have been paused or turned off during the lookup.
            guard await sharesLocationNow(ownerUserID: ownerUserID, coupleID: coupleID, now: Date()) else { return }
            try await gateway.reportWeather(report)
            lastWeather = MemberStatusReportPolicy.WeatherLookup(
                latitude: point.latitude, longitude: point.longitude, at: now
            )
            // A phone that shares sees the partner's weather, so its widgets need Apple's mark.
            await WeatherMarkStore.refreshIfNeeded()
        } catch {
            // The next wake looks the weather up again.
        }
    }

    private func sharesLocationNow(ownerUserID: UUID, coupleID: UUID, now: Date) async -> Bool {
        let store = SwiftDataLocationVisibilityRepository(container: PaeoniaLocalStore.shared.container)
        guard let visibility = try? await store.load(ownerUserID: ownerUserID, coupleID: coupleID) else {
            return false
        }
        return visibility.viewerSharingEnabled && visibility.pausedUntil(at: now) == nil
    }
}
