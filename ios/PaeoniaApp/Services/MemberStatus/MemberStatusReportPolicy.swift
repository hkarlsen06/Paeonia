import Foundation

/// When this phone sends its battery again.
nonisolated enum MemberStatusReportPolicy {
    struct SentBattery: Equatable, Sendable {
        let level: Int
        let isCharging: Bool
        let at: Date
    }

    enum Cadence: Sendable {
        /// Each report can push the partner's widgets, so small changes wait.
        case usual
        /// The partner has the app open with this person and sees the level as it moves.
        case partnerInApp

        var batteryStep: Int {
            switch self {
            case .usual: 5
            case .partnerInApp: 1
            }
        }

        /// A report this old is sent again even when nothing moved.
        var refreshInterval: TimeInterval {
            switch self {
            case .usual: 30 * 60
            case .partnerInApp: 5 * 60
            }
        }
    }

    /// Nothing sent this launch, charging started or stopped, the level moved a step, or the
    /// cadence's interval passed.
    static func sendsBattery(_ report: OwnBatteryReport, after last: SentBattery?, cadence: Cadence) -> Bool {
        guard let last else { return true }
        return last.isCharging != report.isCharging
            || abs(last.level - report.level) >= cadence.batteryStep
            || report.readAt.timeIntervalSince(last.at) >= cadence.refreshInterval
    }
}
