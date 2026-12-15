import UIKit

/// Sends this phone's battery to the partner (`MemberStatusGateway`), as often as
/// `MemberStatusReportPolicy` allows, one report at a time. A report that fails is dropped, and the
/// next wake sends a fresh one. The viewer's phone looks up weather separately.
@MainActor
final class MemberStatusReporter {
    static let shared = MemberStatusReporter()

    private lazy var gateway: any MemberStatusGateway = LiveMemberStatusGateway.make()
    private var lastBattery: MemberStatusReportPolicy.SentBattery?
    private var isSendingBattery = false
    private var batteryObservers: [any NSObjectProtocol] = []
    private var cadence: MemberStatusReportPolicy.Cadence = .usual
    /// The server's answer to the last report. The minute reports wait while it is no, and any other
    /// report, such as the one at launch, asks again.
    private var sharesBattery = true
    private var closeFollows: Set<CloseFollow> = []
    private var minuteReports: Task<Void, Never>?

    /// Why the partner follows this phone's battery closely.
    enum CloseFollow: Hashable {
        /// The partner has the app open with this person (`PartnerStatusModel`).
        case partnerInApp
        /// The two are on a call (`CallEngine`), which keeps the app running in the background too.
        case call
    }

    /// While any reason holds, the phone sends its battery at once and then every minute, moved or
    /// not, so the partner sees how old it is to the minute.
    func follow(closely: Bool, because reason: CloseFollow) {
        if closely {
            closeFollows.insert(reason)
        } else {
            closeFollows.remove(reason)
        }
        cadence = closeFollows.isEmpty ? .usual : .followedClosely
        if closeFollows.isEmpty {
            minuteReports?.cancel()
            minuteReports = nil
        } else if minuteReports == nil {
            minuteReports = Task {
                repeat {
                    if sharesBattery { await reportBattery() }
                } while (try? await Task.sleep(for: .seconds(60))) != nil
            }
        }
    }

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
            sharesBattery = try await gateway.reportBattery(report)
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
