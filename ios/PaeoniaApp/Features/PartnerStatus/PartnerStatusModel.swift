import Foundation
import Observation

/// The partner's battery, weather and time zone for the Us tab, and this person's own "Share my
/// battery". `MainTabView` owns one, puts it in the environment, and runs it while the app is in the
/// foreground for the signed-in couple.
@MainActor
@Observable
final class PartnerStatusModel {
    /// The last reading. It stays while the subscription is down, because each value carries the
    /// time it was read and the views hide one that is too old. Whether the partner is in the app
    /// carries no such time, so it is cleared until the next reading (`forgetPartnerPresence`).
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
    private let setBatteryCadence: @MainActor (MemberStatusReportPolicy.Cadence) -> Void
    private let saveWeatherMark: @MainActor () -> Void
    private var hasSavedWeatherMark = false
    private var lastFreshStatusRequest: Date?
    private let outbox: TalkStatusOutbox
    private let accountID: @MainActor () -> String?

    /// The app asks for a fresh status at most this often. The server waits longer between wakes.
    static let freshStatusRequestSpacing: TimeInterval = 5 * 60
    /// How often the app checks the battery and asks again while the partner is in the app.
    static let partnerInAppCheckInterval: Duration = .seconds(60)

    /// `sendBattery` reports this phone's battery. A run calls it as it ends, which is when the app
    /// goes to the background, so the partner sees the level the phone had as it closed. Saving
    /// "Share my battery" on calls it with `force`, so the partner sees the level at once.
    /// `setBatteryCadence` tells the reporter how closely the partner follows the battery.
    /// `saveWeatherMark` runs once the partner's weather shows, because the widgets then need Apple's mark.
    init(
        gateway: any MemberStatusGateway,
        sendBattery: @escaping @MainActor (_ force: Bool) -> Void = { force in
            Task { await MemberStatusReporter.shared.reportBattery(force: force) }
        },
        setBatteryCadence: @escaping @MainActor (MemberStatusReportPolicy.Cadence) -> Void = { cadence in
            MemberStatusReporter.shared.cadence = cadence
        },
        saveWeatherMark: @escaping @MainActor () -> Void = {
            Task { await WeatherMarkStore.refreshIfNeeded() }
        },
        outbox: TalkStatusOutbox = .appGroup,
        accountID: @escaping @MainActor () -> String? = { PaeoniaClerk.currentAccountID() }
    ) {
        self.gateway = gateway
        self.sendBattery = sendBattery
        self.setBatteryCadence = setBatteryCadence
        self.saveWeatherMark = saveWeatherMark
        self.outbox = outbox
        self.accountID = accountID
    }

    static func live() -> PartnerStatusModel {
        PartnerStatusModel(gateway: LiveMemberStatusGateway.make())
    }

    /// Follows the partner's status until the task is cancelled. A new couple starts from nothing.
    func run(coupleID: UUID) async {
        defer {
            setBatteryCadence(.usual)
            sendBattery(false)
        }
        if self.coupleID != coupleID {
            self.coupleID = coupleID
            reading = nil
            lastFreshStatusRequest = nil
        }
        forgetPartnerPresence()
        // A Focus that changed while the app was closed may not have reached the server.
        if let accountID = accountID() {
            await outbox.flush(using: gateway, accountID: accountID)
        }
        let freshStatus = Task { await askForFreshStatus() }
        defer { freshStatus.cancel() }
        let keepFresh = Task { await keepFreshWhilePartnerInApp() }
        defer { keepFresh.cancel() }
        for await next in gateway.readings() {
            guard !Task.isCancelled else { return }
            let wasPartnerInApp = isPartnerInApp
            if let next {
                reading = next
                if next.weather != nil, !hasSavedWeatherMark {
                    hasSavedWeatherMark = true
                    saveWeatherMark()
                }
                confirmedSharesBattery = next.sharesBattery
                if !isSavingSharesBattery { sharesBattery = next.sharesBattery }
            } else {
                forgetPartnerPresence()
            }
            if isPartnerInApp != wasPartnerInApp { partnerInAppChanged() }
        }
    }

    /// The partner has the app open, and the two see each other there. Only then does the server say so.
    private var isPartnerInApp: Bool { reading?.partnerInApp == true }

    /// While the partner has the app open with this person, each phone sends its own battery every
    /// minute, so the other sees how old it is to the minute, and asks for the other's weather every
    /// five minutes. Both start as soon as the partner comes.
    private func partnerInAppChanged() {
        setBatteryCadence(isPartnerInApp ? .partnerInApp : .usual)
        guard isPartnerInApp else { return }
        if confirmedSharesBattery { sendBattery(false) }
        lastFreshStatusRequest = nil
        Task { await askForFreshStatus() }
    }

    private func keepFreshWhilePartnerInApp() async {
        while (try? await Task.sleep(for: Self.partnerInAppCheckInterval)) != nil {
            guard isPartnerInApp else { continue }
            if confirmedSharesBattery { sendBattery(false) }
            await askForFreshStatus()
        }
    }

    /// The partner may have come or gone since the last reading, so no "last in the app" shows.
    private func forgetPartnerPresence() {
        reading?.partnerInApp = false
        reading?.partnerLastInAppAt = nil
    }

    /// Asks the server to bring the partner's battery and weather up to date when they are old. The
    /// app asks as it comes to the front, as the partner's status sheet opens and while the partner is
    /// in the app (`partnerInAppChanged`). The partner's phone
    /// may not answer, and what arrives comes through the subscription.
    func askForFreshStatus(now: Date = .now) async {
        if let last = lastFreshStatusRequest, now.timeIntervalSince(last) < Self.freshStatusRequestSpacing {
            return
        }
        lastFreshStatusRequest = now
        do {
            try await gateway.refreshPartnerStatus()
        } catch {
            // A request that did not reach the server may be tried again at once.
            lastFreshStatusRequest = nil
        }
    }

    /// Shows this person as busy for `choice`, or free with nil. The change waits in
    /// `TalkStatusOutbox` until the server has it. False when it has not reached the server yet.
    func setBusy(_ choice: BusyChoice?, now: Date = .now) async -> Bool {
        guard let accountID = accountID() else { return false }
        outbox.save(
            TalkStatusChange(
                busy: choice != nil, until: choice?.end(after: now, calendar: .current), source: .manual, setAt: now),
            for: accountID)
        await outbox.flush(using: gateway, accountID: accountID)
        return outbox.pending(for: accountID) == nil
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
