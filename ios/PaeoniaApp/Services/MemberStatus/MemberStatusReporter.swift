import UIKit

/// Sends this phone's battery to the partner (`MemberStatusGateway`), as often as
/// `MemberStatusReportPolicy` allows, one report at a time. A report that fails is dropped, and the
/// next wake sends a fresh one. The server looks up the weather itself.
@MainActor
final class MemberStatusReporter {
    static let shared = MemberStatusReporter()

    private lazy var gateway: any MemberStatusGateway = LiveMemberStatusGateway.make()
    private var lastBattery: MemberStatusReportPolicy.SentBattery?
    private var isSendingBattery = false
    private var batteryObservers: [any NSObjectProtocol] = []
    /// `PartnerStatusModel` sets it while the partner has the app open with this person.
    var cadence: MemberStatusReportPolicy.Cadence = .usual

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
              force || MemberStatusReportPolicy.sendsBattery(report, after: lastBattery, cadence: cadence)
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
            let sharesBattery = try await gateway.reportBattery(report)
            lastBattery = MemberStatusReportPolicy.SentBattery(
                level: report.level, isCharging: report.isCharging, at: report.readAt
            )
            // A phone that keeps its battery to itself has no reason to wake for it.
            if sharesBattery {
                await BatteryRefreshTask.schedule()
            } else {
                BatteryRefreshTask.cancel()
            }
        } catch {
            // The next wake sends a fresh reading. Without a couple with access, the server keeps
            // nothing until that changes. Being signed out is not judged here, because a phone
            // launched before its first unlock looks signed out (`BatteryRefreshTask` decides).
            if case let .server(code, _) = error as? PaeoniaConvexError, code == PaeoniaConvexError.accessDeniedCode {
                BatteryRefreshTask.cancel()
            }
        }
    }
}
