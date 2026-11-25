import Foundation

/// When this phone sends its battery again. Each report can push the partner's widgets, so small
/// changes wait.
nonisolated enum MemberStatusReportPolicy {
    struct SentBattery: Equatable, Sendable {
        let level: Int
        let isCharging: Bool
        let at: Date
    }

    /// A report this old is sent again even when nothing moved.
    static let refreshInterval: TimeInterval = 30 * 60
    static let batteryStep = 5

    /// Nothing sent this launch, charging started or stopped, the level moved 5 points, or half an hour passed.
    static func sendsBattery(_ report: OwnBatteryReport, after last: SentBattery?) -> Bool {
        guard let last else { return true }
        return last.isCharging != report.isCharging
            || abs(last.level - report.level) >= batteryStep
            || report.readAt.timeIntervalSince(last.at) >= refreshInterval
    }
}
