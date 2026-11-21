import Foundation
import Observation

/// The partner's battery, weather and time zone for the Us tab, and this person's own "Share my
/// battery". `MainTabView` owns one, puts it in the environment, and runs it while the app is in the
/// foreground for the signed-in couple.
@MainActor
@Observable
final class PartnerStatusModel {
    /// The last reading. It stays while the subscription is down, because each value carries the
    /// time it was read and the views hide one that is too old.
    private(set) var reading: PartnerStatusReading?
    /// "Share my battery", as the switch shows it. It moves at once and goes back if the save fails.
    private(set) var sharesBattery = true
    /// A reading has said what "Share my battery" is. The switch waits for it.
    var isSettingLoaded: Bool { reading != nil }

    private let gateway: any MemberStatusGateway
    private var confirmedSharesBattery = true
    private var isSavingSharesBattery = false
    private var coupleID: UUID?
    private let sendBattery: @MainActor (_ force: Bool) -> Void

    /// `sendBattery` reports this phone's battery. A run calls it as it ends, which is when the app
    /// goes to the background, so the partner sees the level the phone had as it closed. Saving
    /// "Share my battery" on calls it with `force`, so the partner sees the level at once.
    init(
        gateway: any MemberStatusGateway,
        sendBattery: @escaping @MainActor (_ force: Bool) -> Void = { force in
            Task { await MemberStatusReporter.shared.reportBattery(force: force) }
        }
    ) {
        self.gateway = gateway
        self.sendBattery = sendBattery
    }

    static func live() -> PartnerStatusModel {
        PartnerStatusModel(gateway: LiveMemberStatusGateway.make())
    }

    /// Follows the partner's status until the task is cancelled. A new couple starts from nothing.
    func run(coupleID: UUID) async {
        defer { sendBattery(false) }
        if self.coupleID != coupleID {
            self.coupleID = coupleID
            reading = nil
        }
        for await next in gateway.readings() {
            guard !Task.isCancelled else { return }
            guard let next else { continue }
            reading = next
            confirmedSharesBattery = next.sharesBattery
            if !isSavingSharesBattery { sharesBattery = next.sharesBattery }
        }
    }

    /// Turns "Share my battery" on or off. The switch moves at once, one save runs at a time, and a
    /// failed save puts back what the server last confirmed. False when the save failed.
    func setSharesBattery(_ shares: Bool) async -> Bool {
        guard shares != sharesBattery else { return true }
        sharesBattery = shares
        guard !isSavingSharesBattery else { return true }
        isSavingSharesBattery = true
        defer { isSavingSharesBattery = false }
        while sharesBattery != confirmedSharesBattery {
            do {
                confirmedSharesBattery = try await gateway.setSharesBattery(sharesBattery)
            } catch {
                sharesBattery = confirmedSharesBattery
                return false
            }
        }
        if confirmedSharesBattery { sendBattery(true) }
        return true
    }
}
