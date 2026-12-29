import CoreLocation
import Foundation
import Observation
import UIKit

/// Which location feeds should run right now. Kept pure so the rules are testable.
nonisolated struct LocationUpdatePlan: Equatable, Sendable {
    /// One position a minute while the app is on screen
    /// (`RoutineLocationThrottle.openCheckInterval`).
    let checksWhileOpen: Bool
    /// iOS's significant-change service, which wakes Paeonia after the phone
    /// moves a good distance (roughly 500 m or more), even when it is closed.
    let watchesWhileClosed: Bool
    /// What the app tells Core Location it needs. Since iOS 18, Always access
    /// only works while the app holds a `CLServiceSession` for it.
    let sessionGoal: SessionGoal?

    nonisolated enum SessionGoal: Equatable, Sendable {
        case whenInUse
        case always
    }

    /// A pause stops the checks while the app is open. The significant-change
    /// service keeps running, so iOS can still relaunch the app, but the uploader
    /// sends nothing until the pause ends. Sharing stays on, so a pause never
    /// clears the choice for updates while closed.
    static func resolve(
        isAppActive: Bool,
        sharingEnabled: Bool?,
        isPaused: Bool = false,
        hasIdentity: Bool,
        authorization: CLAuthorizationStatus,
        prefersUpdatesWhileClosed: Bool
    ) -> Self {
        let isAuthorized = authorization == .authorizedWhenInUse || authorization == .authorizedAlways
        // `nil` sharing means the app has not loaded the choice yet, as on a
        // launch in the background. The uploader checks it before sending.
        let wantsClosedUpdates = prefersUpdatesWhileClosed && sharingEnabled != false && hasIdentity
        // A session brings up iOS's location question by itself, so none is held
        // until the primer has asked. The Always goal does not wait for the Always
        // grant, so the session can bring up iOS's question about that.
        let sessionGoal: SessionGoal? = if authorization == .notDetermined {
            nil
        } else if wantsClosedUpdates {
            .always
        } else if isAppActive, sharingEnabled == true, !isPaused, hasIdentity {
            .whenInUse
        } else {
            nil
        }
        return Self(
            checksWhileOpen: isAppActive && sharingEnabled == true && !isPaused && hasIdentity && isAuthorized,
            watchesWhileClosed: wantsClosedUpdates && authorization == .authorizedAlways,
            sessionGoal: sessionGoal
        )
    }
}

/// Owns the location updates that run without a tap. While the app is open, the
/// location view model looks up one position a minute and sends it through the
/// outbox. The developer chose this over a continuous feed, which kept GPS on
/// for as long as the app was open and cost a few percent of a CPU core during
/// calls. When the person turns on updates while closed and allows Always, iOS
/// wakes the app after bigger moves and `BackgroundLocationUploader` sends the
/// position directly.
///
/// A `CLServiceSession` backs both. iOS 18 and later only honor Always
/// access while the app holds one, and a session must be taken again at every
/// launch, including a relaunch in the background, because Core Location waits
/// only a few seconds for it. `resumeAfterLaunch` does that through `apply`.
/// The app does not set `NSLocationRequireExplicitServiceSession`, so iOS also
/// keeps its own implicit when-in-use session for the open-app checks.
///
/// No `location` background mode is used. The significant-change service does
/// not need one, and it is far lighter on battery than continuous updates.
@Observable
final class LocationUpdateController: NSObject {
    static let shared = LocationUpdateController()

    private enum Key {
        static let prefersUpdatesWhileClosed = "paeonia.location.updatesWhileClosed"
        static let userID = "paeonia.location.updatesWhileClosed.userID"
        static let coupleID = "paeonia.location.updatesWhileClosed.coupleID"
        /// The Clerk account that made the choice. A send needs the same account
        /// signed in, so an expired session followed by a different sign-in never
        /// sends under the wrong person.
        static let accountID = "paeonia.location.updatesWhileClosed.accountID"
        /// The phone the choice was made on. A backup restored to a new phone
        /// brings the switch along, and the new phone's owner has not said yes there.
        static let deviceID = "paeonia.location.updatesWhileClosed.deviceID"
        /// The switch was turned off here and the server has not heard it yet.
        static let turnedOffHere = "paeonia.location.updatesWhileClosed.turnedOffHere"
        /// When sharing was turned on, in the server's words. Another time means
        /// that sharing was off in between, which ended this choice.
        static let sharingSince = "paeonia.location.updatesWhileClosed.sharingSince"
        /// The couple has no access for now, as when a subscription lapses.
        static let waitsForAccess = "paeonia.location.updatesWhileClosed.waitsForAccess"

        static let ofTheChoice = [userID, coupleID, accountID, turnedOffHere, sharingSince, waitsForAccess]
    }

    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var uploader: BackgroundLocationUploader?
    @ObservationIgnored private let deviceStateReporter: LocationDeviceStateReporter
    @ObservationIgnored private let deviceID: String?
    @ObservationIgnored private var deliveryTask: Task<Void, Never>?
    /// Set by the root view. Called as soon as the checks start, so the partner
    /// never waits a minute for a fresh place, then once a minute while they run.
    @ObservationIgnored var onCheckWhileOpen: (() async -> Void)?
    @ObservationIgnored private var openCheckTask: Task<Void, Never>?

    private(set) var authorization: CLAuthorizationStatus
    /// The person's choice on this phone. It only takes effect with Always access.
    private(set) var prefersUpdatesWhileClosed: Bool
    /// The root shows the app's own question about updates while closed.
    /// See `offerUpdatesWhileClosed`.
    var asksAboutUpdatesWhileClosed = false

    @ObservationIgnored private var sharingEnabled: Bool?
    @ObservationIgnored private var isSharingPaused = false
    /// Set while a silent push waits for the one position it asked for.
    @ObservationIgnored private var awaitingResumeFix = false
    @ObservationIgnored private var isAppActive = false
    @ObservationIgnored private var appliedPlan: LocationUpdatePlan?
    @ObservationIgnored private var serviceSession: CLServiceSession?

    init(
        defaults: UserDefaults = .standard,
        deviceStateReporter: LocationDeviceStateReporter = LocationDeviceStateReporter(),
        deviceID: String? = UIDevice.current.identifierForVendor?.uuidString
    ) {
        self.defaults = defaults
        self.deviceStateReporter = deviceStateReporter
        self.deviceID = deviceID
        authorization = manager.authorizationStatus
        prefersUpdatesWhileClosed = defaults.bool(forKey: Key.prefersUpdatesWhileClosed)
        super.init()
        if prefersUpdatesWhileClosed {
            let chosenOn = defaults.string(forKey: Key.deviceID)
            if Self.isChoice(madeOn: chosenOn, validOn: deviceID, authorization: authorization) {
                if chosenOn == nil { defaults.set(deviceID, forKey: Key.deviceID) }
            } else {
                setPrefersUpdatesWhileClosed(false)
            }
        }
        manager.delegate = self
        // For the one position after a pause ends. The significant-change service ignores it.
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        deviceStateReporter.currentState = { [unowned self] in currentDeviceState }
        deviceStateReporter.handleAnswer = { [unowned self] state, answer in
            takeServerAnswer(answer, to: state)
        }
    }

    /// 1.1 and earlier didn't write down the phone, and copied the choice to every phone the person
    /// signed in on. iOS only allows Always after a yes on the phone itself, so that decides.
    nonisolated static func isChoice(
        madeOn chosenOn: String?, validOn deviceID: String?, authorization: CLAuthorizationStatus
    ) -> Bool {
        guard let chosenOn else { return authorization == .authorizedAlways }
        return deviceID == nil || chosenOn == deviceID
    }

    /// Whether updates while closed are actually running: chosen and allowed.
    var updatesWhileClosedActive: Bool {
        prefersUpdatesWhileClosed && authorization == .authorizedAlways
    }

    /// Runs `resume` once the choices on this phone can be read. Between a restart and the first
    /// unlock they can't, and the controller reads them only when it is made. So it is made after the
    /// unlock. Until then the app shares nothing, and iOS goes on watching for moves as it did.
    static func resumeOnceReadable(
        _ isReadable: @escaping () -> Bool = { PaeoniaLocalStore.isReadable },
        in center: NotificationCenter = .default,
        resume: @escaping () -> Void = { shared.resumeAfterLaunch() }
    ) {
        guard !isReadable() else { return resume() }
        Task {
            // Listening before the check, so an unlock in between isn't missed.
            var unlocks = center.notifications(named: UIApplication.protectedDataDidBecomeAvailableNotification)
                .map { _ in }.makeAsyncIterator()
            while !isReadable() { await unlocks.next() }
            resume()
        }
    }

    /// Call at every app launch, including launches in the background. iOS
    /// relaunches a closed app for a significant move and delivers the position
    /// to the location manager that is set up here.
    func resumeAfterLaunch() {
        apply()
    }

    /// Called by the root view when the signed-in couple, the sharing choice,
    /// or the app's foreground state changes. `sharingEnabled` is `nil` until
    /// the choice has loaded. `isSharingPaused` is true while sharing is on but
    /// paused.
    func update(
        identity: LocationIdentity,
        sharingEnabled: Bool?,
        isSharingPaused: Bool = false,
        isAppActive: Bool
    ) {
        self.isAppActive = isAppActive
        self.sharingEnabled = sharingEnabled
        self.isSharingPaused = isSharingPaused
        if let userID = identity.currentUserID, let coupleID = identity.coupleID {
            let stored = storedIdentity
            let accountID = PaeoniaClerk.currentAccountID()
            let storedAccountID = defaults.string(forKey: Key.accountID)
            let changedIdentity = stored.map { $0.userID != userID || $0.coupleID != coupleID } ?? false
            let changedAccount = accountID != nil && storedAccountID != nil && accountID != storedAccountID
            if changedIdentity || changedAccount {
                // Another account or relationship never inherits this choice.
                forgetChoice()
            }
            defaults.set(userID.uuidString, forKey: Key.userID)
            defaults.set(coupleID.uuidString, forKey: Key.coupleID)
            if let accountID {
                defaults.set(accountID, forKey: Key.accountID)
            }
        }
        if sharingEnabled == false {
            // Turning sharing off also ends updates while closed. Turning it
            // back on later does not quietly restart them. The server clears
            // its copy of the choice at the same time.
            setPrefersUpdatesWhileClosed(false)
        }
        if sharingEnabled != nil { defaults.removeObject(forKey: Key.waitsForAccess) }
        apply()
        deviceStateReporter.report()
    }

    /// The switch in Location settings. Turning it on asks iOS for Always
    /// access if Paeonia only has While Using. iOS shows that question once;
    /// after that the settings screen points to the Settings app.
    func setUpdatesWhileClosed(_ enabled: Bool) {
        setPrefersUpdatesWhileClosed(enabled)
        defaults.set(!enabled, forKey: Key.turnedOffHere)
        defaults.removeObject(forKey: Key.sharingSince)
        if enabled { defaults.set(deviceID, forKey: Key.deviceID) }
        if enabled, authorization == .authorizedWhenInUse || authorization == .notDetermined {
            manager.requestAlwaysAuthorization()
        }
        apply()
        deviceStateReporter.report()
    }

    /// Called right after someone turns sharing on from the map card or the
    /// primer. The app asks whether to share while closed, and only a yes
    /// turns it on (`setUpdatesWhileClosed`), which then asks iOS for Always
    /// if Paeonia only has While Using.
    func offerUpdatesWhileClosed() {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            asksAboutUpdatesWhileClosed = !prefersUpdatesWhileClosed
        default:
            break
        }
    }

    /// Archive loss can finish after the account or relationship changed.
    func resetUpdatesWhileClosed(owner: UUID, couple: UUID) {
        guard let storedIdentity, storedIdentity.userID == owner, storedIdentity.coupleID == couple else { return }
        resetUpdatesWhileClosed()
    }

    /// Stops updates while closed and forgets the choice. Used when local
    /// private data is cleared: signing out, account deletion, or the
    /// relationship ending.
    func resetUpdatesWhileClosed() {
        asksAboutUpdatesWhileClosed = false
        forgetChoice()
        deviceStateReporter.forget()
        apply()
    }

    /// Stops updates while closed until the couple has access again. The choice was made on this
    /// phone, so a lapsed subscription doesn't undo it.
    func suspendUpdatesWhileClosed() {
        deliveryTask?.cancel()
        asksAboutUpdatesWhileClosed = false
        defaults.set(true, forKey: Key.waitsForAccess)
        deviceStateReporter.forget()
        apply()
    }

    private func forgetChoice() {
        setPrefersUpdatesWhileClosed(false)
        Key.ofTheChoice.forEach(defaults.removeObject)
    }

    private var storedIdentity: (userID: UUID, coupleID: UUID)? {
        guard let userID = defaults.string(forKey: Key.userID).flatMap(UUID.init(uuidString:)),
              let coupleID = defaults.string(forKey: Key.coupleID).flatMap(UUID.init(uuidString:))
        else {
            return nil
        }
        return (userID, coupleID)
    }

    private func setPrefersUpdatesWhileClosed(_ enabled: Bool) {
        if !enabled {
            // An upload that has not finished must not send or save after this.
            deliveryTask?.cancel()
        }
        guard prefersUpdatesWhileClosed != enabled else { return }
        prefersUpdatesWhileClosed = enabled
        defaults.set(enabled, forKey: Key.prefersUpdatesWhileClosed)
    }

    private func apply() {
        let plan = LocationUpdatePlan.resolve(
            isAppActive: isAppActive,
            sharingEnabled: sharingEnabled,
            isPaused: isSharingPaused,
            hasIdentity: storedIdentity != nil,
            authorization: authorization,
            prefersUpdatesWhileClosed: prefersUpdatesWhileClosed && !defaults.bool(forKey: Key.waitsForAccess)
        )
        guard plan != appliedPlan else { return }
        if plan.sessionGoal != appliedPlan?.sessionGoal {
            applySessionGoal(plan.sessionGoal)
        }
        if plan.checksWhileOpen != appliedPlan?.checksWhileOpen {
            openCheckTask?.cancel()
            openCheckTask = nil
            if plan.checksWhileOpen {
                openCheckTask = Task { [weak self] in
                    repeat {
                        await self?.onCheckWhileOpen?()
                    } while (try? await Task.sleep(for: .seconds(RoutineLocationThrottle.openCheckInterval))) != nil
                }
            }
        }
        if plan.watchesWhileClosed != appliedPlan?.watchesWhileClosed {
            if plan.watchesWhileClosed {
                manager.startMonitoringSignificantLocationChanges()
            } else {
                manager.stopMonitoringSignificantLocationChanges()
            }
        }
        appliedPlan = plan
    }

    /// Takes the new session before letting go of the old one, so authorization
    /// never lapses while the goal changes.
    private func applySessionGoal(_ goal: LocationUpdatePlan.SessionGoal?) {
        let previous = serviceSession
        serviceSession = switch goal {
        case .whenInUse: CLServiceSession(authorization: .whenInUse)
        case .always: CLServiceSession(authorization: .always)
        case nil: nil
        }
        previous?.invalidate()
    }

    /// A silent push says a pause has just ended. Without it, the partner would
    /// see no position until the person next moved a long way. This asks for one
    /// position, sends it, and returns, because iOS ends a silent push's run after
    /// about 30 seconds. It does nothing unless updates while closed are on and
    /// allowed, since only then can the phone send in the background.
    func shareAfterPauseEnded() async {
        guard updatesWhileClosedActive else { return }
        let backgroundTask = BackgroundTaskToken(name: "Resume location sharing")
        defer {
            awaitingResumeFix = false
            backgroundTask.end()
        }
        awaitingResumeFix = true
        manager.requestLocation()
        var waitedHalfSeconds = 0
        while awaitingResumeFix, waitedHalfSeconds < 50 {
            try? await Task.sleep(for: .milliseconds(500))
            waitedHalfSeconds += 1
        }
    }

    private func deliver(_ location: LocationPoint) async {
        defer { awaitingResumeFix = false }
        // An open app sends through its own checks.
        guard UIApplication.shared.applicationState != .active,
              appliedPlan?.watchesWhileClosed == true
        else {
            return
        }

        // One delivery at a time. A newer position replaces one still running,
        // and clearing the choice cancels whichever is running, including its
        // wait for Clerk.
        deliveryTask?.cancel()
        let delivery = Task { await sendWhileClosed(location) }
        deliveryTask = delivery
        await delivery.value
        if deliveryTask == delivery {
            deliveryTask = nil
        }
    }

    private func sendWhileClosed(_ location: LocationPoint) async {
        // iOS gives a woken app only a few seconds. Ask for enough time to
        // finish one small request.
        let backgroundTask = BackgroundTaskToken(name: "Location update")
        defer { backgroundTask.end() }
        let accountID = await PaeoniaClerk.loadedAccountID()

        // Check everything again after the wait. The choice, the couple, or
        // the account may have changed meanwhile.
        guard !Task.isCancelled,
              appliedPlan?.watchesWhileClosed == true,
              let identity = storedIdentity,
              let accountID,
              accountID == defaults.string(forKey: Key.accountID)
        else {
            return
        }
        guard let uploader = makeUploader() else { return }

        let outcome = await uploader.upload(location, ownerUserID: identity.userID, coupleID: identity.coupleID)
        if outcome == .sent {
            // The receiving phone chooses whether to fetch weather locally.
            await MemberStatusReporter.shared.reportBattery()
        }
        if outcome == .sharingOff {
            setPrefersUpdatesWhileClosed(false)
            apply()
        }
    }

    /// `nil` while the local store cannot open. Without it there is no way to
    /// check the sharing choice, so nothing is sent.
    private func makeUploader() -> BackgroundLocationUploader? {
        if let uploader {
            return uploader
        }
        guard let localStore = PaeoniaLocalStore.sharedIfAvailable else { return nil }
        let made = BackgroundLocationUploader(
            gateway: (try? PaeoniaConvexClientProvider.shared.client()).map { LiveLocationGateway(client: $0) },
            visibilityStore: SwiftDataLocationVisibilityRepository(container: localStore.container),
            ownLocationStore: SwiftDataOwnLocationSnapshotRepository(container: localStore.container)
        )
        uploader = made
        return made
    }
}

extension LocationUpdateController {
    /// Tells the server this phone's choice and iOS access while the app is
    /// open: once per launch and after either changes. The server has one
    /// answer for all of the person's phones, so a phone where the switch was
    /// never on says nothing about it.
    private var currentDeviceState: LocationDeviceState? {
        guard isAppActive, !defaults.bool(forKey: Key.waitsForAccess),
              let identity = storedIdentity,
              let permission = LocationPermission(authorization)
        else {
            return nil
        }
        let choice: Bool? = prefersUpdatesWhileClosed ? true
            : defaults.bool(forKey: Key.turnedOffHere) ? false : nil
        return LocationDeviceState(
            userID: identity.userID, coupleID: identity.coupleID, updatesWhileClosed: choice, permission: permission
        )
    }

    /// Returns the state the server now holds, or `nil` to report again.
    private func takeServerAnswer(
        _ answer: ReportLocationDeviceStateResponse, to state: LocationDeviceState
    ) -> LocationDeviceState? {
        guard let identity = storedIdentity,
              identity.userID == state.userID,
              identity.coupleID == state.coupleID
        else {
            return nil
        }
        guard let choice = state.updatesWhileClosed else { return state }
        // The server turns the choice off while it does not know sharing
        // is on yet. Report again at the next change, once it does.
        guard answer.updatesWhileClosed == choice else { return nil }
        guard choice else {
            defaults.removeObject(forKey: Key.turnedOffHere)
            return LocationDeviceState(
                userID: state.userID, coupleID: state.coupleID, updatesWhileClosed: nil, permission: state.permission
            )
        }
        guard prefersUpdatesWhileClosed, let since = answer.sharingSince else { return state }
        if let known = defaults.string(forKey: Key.sharingSince), known != since {
            // Sharing was turned off on another phone and is on again. That ended updates while closed.
            setUpdatesWhileClosed(false)
            return nil
        }
        defaults.set(since, forKey: Key.sharingSince)
        return state
    }
}

extension LocationUpdateController: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            authorization = status
            apply()
            deviceStateReporter.report()
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let point = LocationPoint(location)
        Task { @MainActor in
            await deliver(point)
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError _: any Error) {
        // A missed position is fine. The next check or significant move sends again.
        Task { @MainActor in
            awaitingResumeFix = false
        }
    }
}

/// Extra background time for one short piece of work, ended exactly once
/// either when the work finishes or when iOS says time is up.
final class BackgroundTaskToken {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    /// `whenTimeIsUp` runs just before iOS pauses the app.
    init(name: String, whenTimeIsUp: @escaping @MainActor () -> Void = {}) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                whenTimeIsUp()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
