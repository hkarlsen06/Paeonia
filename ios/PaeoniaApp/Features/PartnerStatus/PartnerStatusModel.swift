import Foundation
import Observation
import UIKit
import WeatherKit

/// The partner's battery, weather and time zone for the Us tab, and this person's own "Share my
/// battery". `MainTabView` owns one, puts it in the environment, and runs it while the app is in the
/// foreground for the signed-in couple.
@MainActor
@Observable
final class PartnerStatusModel {
    /// The last reading. It stays while the subscription is down, because each value carries the
    /// time it was read and the views hide one that is too old. Whether the partner is in the app
    /// carries no such time. It stays as the app comes back to the front, so the line under the
    /// partner's portrait doesn't blink and move the avatars, and the first reading corrects it.
    /// A failed reading clears it (`forgetPartnerPresence`).
    private(set) var reading: PartnerStatusReading?
    /// "Share my battery", as the switch shows it. It moves at once and goes back if the save fails.
    private(set) var sharesBattery = true
    /// A reading has said what "Share my battery" is. The switch waits for it.
    var isSettingLoaded: Bool { reading != nil }

    private let gateway: any MemberStatusGateway
    private var confirmedSharesBattery = true
    private var isSavingSharesBattery = false
    private var coupleID: UUID?
    @ObservationIgnored private var subscriptionID: UUID?
    private let sendBattery: @MainActor (_ force: Bool) -> Void
    private let followBatteryClosely: @MainActor (Bool) -> Void
    private let saveWeatherMark: Bool
    @ObservationIgnored private var weatherCreditTask: Task<Void, Never>?
    @ObservationIgnored private var weatherLookup: Task<Void, Never>?
    private var lastWeatherAttempt: Date?
    /// The last weather this phone looked up, also from before the app restarted. Nobody can look it up
    /// again while the partner has paused their location, so losing it would show the pause.
    private var lastWeather: LockScreenSnapshot.Weather?
    private let weatherMemory: PartnerWeatherMemory
    private var lastFreshStatusRequest: Date?
    private let outbox: TalkStatusOutbox
    private let accountID: @MainActor () -> String?
    /// Saves what a Focus says now (`ShowBusyFocusFilter.catchUp`).
    private let catchUpWithFocus: @Sendable () async -> Void

    /// The app asks for a fresh status at most this often. The server waits longer between wakes.
    static let freshStatusRequestSpacing: TimeInterval = 5 * 60
    /// How often the app checks whether to ask again while the partner is in the app.
    static let partnerInAppCheckInterval: Duration = .seconds(60)

    /// `sendBattery` reports this phone's battery. A run calls it as it ends, which is when the app
    /// goes to the background, so the partner sees the level the phone had as it closed. Saving
    /// "Share my battery" on calls it with `force`, so the partner sees the level at once.
    /// `followBatteryClosely` tells the reporter whether the partner is in the app with this person.
    /// Developer scenarios leave the widgets' copy of the Weather mark alone and save no weather.
    init(
        gateway: any MemberStatusGateway,
        sendBattery: @escaping @MainActor (_ force: Bool) -> Void = { force in
            Task { await MemberStatusReporter.shared.reportBattery(force: force) }
        },
        followBatteryClosely: @escaping @MainActor (Bool) -> Void = { closely in
            MemberStatusReporter.shared.follow(closely: closely, because: .partnerInApp)
        },
        saveWeatherMark: Bool = true,
        outbox: TalkStatusOutbox = .appGroup,
        accountID: @escaping @MainActor () -> String? = { PaeoniaClerk.currentAccountID() },
        weatherMemory: PartnerWeatherMemory = .none,
        catchUpWithFocus: @escaping @Sendable () async -> Void = {}
    ) {
        self.gateway = gateway
        self.sendBattery = sendBattery
        self.followBatteryClosely = followBatteryClosely
        self.saveWeatherMark = saveWeatherMark
        self.outbox = outbox
        self.accountID = accountID
        self.weatherMemory = weatherMemory
        self.catchUpWithFocus = catchUpWithFocus
    }

    static func live() -> PartnerStatusModel {
        PartnerStatusModel(
            gateway: LiveMemberStatusGateway.make(), weatherMemory: .phone,
            catchUpWithFocus: { await ShowBusyFocusFilter.catchUp() }
        )
    }

    /// Follows the partner's status until the task is cancelled. A new couple starts from nothing.
    func run(coupleID: UUID) async {
        let id = UUID()
        subscriptionID = id
        cancelWeatherLookup()
        defer { finishRun(id) }
        if self.coupleID != coupleID { await startOver(coupleID: coupleID) }
        await sendWaitingTalkStatus()
        guard !Task.isCancelled, subscriptionID == id else { return }
        let freshStatus = Task { await askForFreshStatus() }
        defer { freshStatus.cancel() }
        let keepFresh = Task { await keepFreshWhilePartnerInApp() }
        defer { keepFresh.cancel() }
        // The last run set the usual cadence as it ended, so a partner still in the app counts as new.
        var wasPartnerInApp = false
        for await next in gateway.readings() {
            guard !Task.isCancelled, subscriptionID == id else { return }
            if let next {
                accept(next)
                confirmedSharesBattery = next.sharesBattery
                if !isSavingSharesBattery { sharesBattery = next.sharesBattery }
            } else {
                forgetPartnerPresence()
                cancelWeatherLookup()
                reading?.weatherFixID = nil
                reading?.weather = nil
                publishWidgetStatus(nil)
            }
            if isPartnerInApp != wasPartnerInApp {
                wasPartnerInApp = isPartnerInApp
                partnerInAppChanged()
            }
        }
    }

    /// A Focus that changed while the app was closed may not have reached the server.
    private func sendWaitingTalkStatus() async {
        guard let accountID = accountID() else { return }
        await outbox.flush(using: gateway, accountID: accountID)
        // The Focus must not replace a change that still waits.
        if outbox.pending(for: accountID) == nil { await catchUpWithFocus() }
    }

    private func startOver(coupleID: UUID) async {
        self.coupleID = coupleID
        reading = nil
        lastFreshStatusRequest = nil
        lastWeather = nil
        let saved = await weatherMemory.load(coupleID)
        // Another run may have started meanwhile, for this couple or the next.
        if self.coupleID == coupleID, lastWeather == nil { lastWeather = saved }
    }

    private func finishRun(_ id: UUID) {
        guard subscriptionID == id else { return }
        subscriptionID = nil
        cancelWeatherLookup()
        reading?.weatherFixID = nil
        followBatteryClosely(false)
        sendBattery(false)
    }

    /// Pause or opt-out removes the reference immediately. A new fix invalidates a request
    /// in flight, while a previously completed reading keeps its own short lifetime.
    private func accept(_ update: PartnerStatusReading) {
        var next = update
        if next.weatherFixID != reading?.weatherFixID {
            if weatherLookup != nil || next.weatherFixID == nil { cancelWeatherLookup() }
        }
        if next.weatherFixID != nil { next.weather = lastWeather } else if lastWeather != nil { remember(nil) }
        if reading == nil || next.battery != reading?.battery || next.weather != reading?.weather
            || next.weatherFixID != reading?.weatherFixID || next.partnerTimeZoneID != reading?.partnerTimeZoneID {
            publishWidgetStatus(next)
        }
        reading = next
        if case .current = LockScreenWeather(next.weather, now: .now) { prepareWeatherCredit() }
        requestWeatherIfNeeded(now: .now)
    }

    private func remember(_ weather: LockScreenSnapshot.Weather?) {
        lastWeather = weather
        if let coupleID { weatherMemory.save(weather, coupleID) }
    }

    private func publishWidgetStatus(_ status: PartnerStatusReading?) {
        guard saveWeatherMark, let coupleID else { return }
        Task { await WidgetDetailsPublisher.shared.update(status, coupleID: coupleID) }
    }

    private func cancelWeatherLookup() {
        weatherLookup?.cancel()
        weatherLookup = nil
        lastWeatherAttempt = nil
    }

    private func requestWeatherIfNeeded(now: Date) {
        guard let fixID = reading?.weatherFixID, weatherLookup == nil else { return }
        let spacing = Self.freshStatusRequestSpacing
        if let lastWeatherAttempt, now.timeIntervalSince(lastWeatherAttempt) < spacing { return }
        if let last = reading?.weather?.reportedAt,
           now.timeIntervalSince(last) < (isPartnerInApp ? spacing : 30 * 60) { return }
        lastWeatherAttempt = now
        weatherLookup = Task {
            defer { if !Task.isCancelled { weatherLookup = nil } }
            do {
                let weather = try await gateway.weather(for: fixID)
                guard !Task.isCancelled, reading?.weatherFixID == fixID else { return }
                remember(weather)
                reading?.weather = weather
                publishWidgetStatus(reading)
                if weather != nil { prepareWeatherCredit() }
            } catch {
                // A failed lookup leaves only the previously authorized reading until it ages out.
            }
        }
    }

    /// The partner has the app open, and the two see each other there. Only then does the server say so.
    private var isPartnerInApp: Bool { reading?.partnerInApp == true }

    /// While the partner has the app open with this person, each phone sends its own battery every
    /// minute (`MemberStatusReporter.follow`) and asks for the other's weather every five minutes.
    /// Both start as soon as the partner comes.
    private func partnerInAppChanged() {
        followBatteryClosely(isPartnerInApp)
        guard isPartnerInApp else { return }
        lastFreshStatusRequest = nil
        Task { await askForFreshStatus() }
    }

    private func keepFreshWhilePartnerInApp() async {
        while (try? await Task.sleep(for: Self.partnerInAppCheckInterval)) != nil {
            guard isPartnerInApp else { continue }
            await askForFreshStatus()
        }
    }

    /// The partner may have come or gone since the last reading, so no "last in the app" shows.
    private func forgetPartnerPresence() {
        reading?.partnerInApp = false
        reading?.partnerLastInAppAt = nil
    }

    /// The mark and sources link show together. Keep both ready between taps on the avatar.
    private(set) var weatherCredit: (source: WeatherAttribution, mark: UIImage)?

    private func prepareWeatherCredit() {
        guard weatherCredit == nil, weatherCreditTask == nil else { return }
        weatherCreditTask = Task {
            defer { weatherCreditTask = nil }
            guard let source = try? await WeatherService.shared.attribution,
                  let mark = await WeatherMarkStore.mark(for: source, saveForWidgets: saveWeatherMark)
            else { return }
            weatherCredit = (source, mark)
        }
    }

    /// A visible row can try once more if the first request was still running when it appeared.
    func loadWeatherAttribution() async {
        await weatherCreditTask?.value
        guard !Task.isCancelled, reading?.weather != nil else { return }
        prepareWeatherCredit()
        await weatherCreditTask?.value
    }

    /// Refreshes the battery through the partner's phone and the weather through WeatherKit. The
    /// app asks as it comes to the front, as the partner's status sheet opens and while the partner is
    /// in the app (`partnerInAppChanged`). The partner's phone
    /// may not answer, and what arrives comes through the subscription.
    func askForFreshStatus(now: Date = .now) async {
        if let last = lastFreshStatusRequest, now.timeIntervalSince(last) < Self.freshStatusRequestSpacing {
            return
        }
        lastFreshStatusRequest = now
        requestWeatherIfNeeded(now: now)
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

/// Where the partner's last weather waits while the app is closed, by couple.
nonisolated struct PartnerWeatherMemory: Sendable {
    var load: @Sendable (UUID) async -> LockScreenSnapshot.Weather?
    var save: @Sendable (LockScreenSnapshot.Weather?, UUID) -> Void

    static let none = PartnerWeatherMemory(load: { _ in nil }, save: { _, _ in })
    static let phone = PartnerWeatherMemory(
        load: { await WidgetDetailsPublisher.shared.savedWeather(coupleID: $0) },
        save: { weather, couple in
            Task { await WidgetDetailsPublisher.shared.saveWeather(weather, coupleID: couple) }
        }
    )
}
