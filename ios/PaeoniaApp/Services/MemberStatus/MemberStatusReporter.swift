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
            let stored = try await gateway.reportBattery(report)
            lastBattery = MemberStatusReportPolicy.SentBattery(
                level: report.level, isCharging: report.isCharging, at: report.readAt
            )
            // A phone whose battery the server does not keep has no reason to wake for it.
            if stored {
                await BatteryRefreshTask.schedule()
            } else {
                BatteryRefreshTask.cancel()
            }
        } catch {
            // The next wake sends a fresh reading. A phone without access stops waking for it.
            if Self.endsAccess(error) {
                BatteryRefreshTask.cancel()
            }
        }
    }

    /// Signed out, or no couple with access: the server will keep nothing until that changes.
    private static func endsAccess(_ error: any Error) -> Bool {
        switch error as? PaeoniaConvexError {
        case .notAuthenticated: true
        case let .server(code, _): code == PaeoniaConvexError.accessDeniedCode
        default: false
        }
    }
}
