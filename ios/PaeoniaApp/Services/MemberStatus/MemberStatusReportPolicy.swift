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
        /// The partner has the app open with this person. Every check sends, unchanged or not, so the
        /// partner sees the level and how old it is to the minute (`PartnerStatusModel`).
        case partnerInApp
    }

    /// The `.usual` cadence sends again for a move of this many points.
    static let usualBatteryStep = 5
    /// The `.usual` cadence sends a report this old again even when nothing moved.
    static let usualRefreshInterval: TimeInterval = 30 * 60

    /// Nothing sent this launch, the partner is in the app, charging started or stopped, the level
    /// moved a step, or the last report is old.
    static func sendsBattery(_ report: OwnBatteryReport, after last: SentBattery?, cadence: Cadence) -> Bool {
        guard let last, cadence == .usual else { return true }
        return last.isCharging != report.isCharging
            || abs(last.level - report.level) >= usualBatteryStep
            || report.readAt.timeIntervalSince(last.at) >= usualRefreshInterval
    }
}
