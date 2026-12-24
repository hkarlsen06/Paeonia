import Foundation
import Observation

/// What the person just sent their partner. The asks after sharing use it.
enum PartnerShare: Equatable {
    case drawing
    /// `awaitsPartner` is true for a daily question the partner has not answered yet.
    case answer(awaitsPartner: Bool)
}

/// Decides when the permission primers show. Each waits until the person has sent
/// their partner something, so the ask comes when it makes sense to them.
@Observable
final class RootPairingPermissionPrimerCoordinator {
    enum Primer: String, Identifiable {
        case location
        case notifications
        /// The first notification ask when it follows an answer: picking when the
        /// daily question arrives asks iOS for notifications too.
        case questionTime
        /// The one later ask after "Not now", shown while the partner's answer is still to come.
        case notificationsWhileWaiting
        /// The first question both have answered (`FirstDayEndingView`).
        case firstDayEnding
        /// The same as the first notification ask, with question time.
        case firstDayEndingQuestionTime

        var id: String { rawValue }

        var isFirstDayEnding: Bool {
            self == .firstDayEnding || self == .firstDayEndingQuestionTime
        }
    }

    private struct PushPrimed: Hashable {
        let identity: LocationIdentity
        let primer: Primer
    }

    let pushPrimerStore: any PushPermissionPrimerPersisting
    private let locationPrimerStore: any LocationSharingPrimerPersisting
    /// Each notification ask shows at most once per identity while the app runs.
    private var pushPrimed: Set<PushPrimed> = []
    private var locationPrimedIdentities: Set<LocationIdentity> = []
    private var evaluationGeneration = 0

    private(set) var presentedPrimer: Primer?
    private(set) var presentedIdentity: LocationIdentity?
    /// The presented ending also ends the first day, so Us comes next and points at the things to try.
    private(set) var endingClosesFirstDay = false
    private enum Spotlight {
        case afterCheck(UUID, FirstStepsLanding.Place)
        case shown(FirstStepsLanding)
    }
    private var spotlight: Spotlight?
    /// How Us last opened at the end of onboarding (`FirstStepsLanding.Place`).
    var firstStepsSpotlight: FirstStepsLanding? {
        guard case let .shown(landing) = spotlight else { return nil }
        return landing
    }

    init(
        pushPrimerStore: any PushPermissionPrimerPersisting,
        locationPrimerStore: any LocationSharingPrimerPersisting
    ) {
        self.pushPrimerStore = pushPrimerStore
        self.locationPrimerStore = locationPrimerStore
    }

    /// The location primer needs the saved sharing preference, so it waits
    /// until that is known.
    func presentLocationPrimerIfNeeded(
        identity: LocationIdentity,
        sharingStateIsKnown: Bool,
        sharingEnabled: Bool,
        locationAuthorizationState: ForegroundLocationAuthorizationState
    ) {
        if let presentedIdentity, presentedIdentity != identity {
            dismiss()
        }

        guard let ownerUserID = identity.currentUserID,
              let coupleID = identity.coupleID,
              presentedPrimer == nil,
              sharingStateIsKnown,
              !locationPrimedIdentities.contains(identity)
        else {
            return
        }

        if shouldPresentLocationPrimer(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            sharingEnabled: sharingEnabled,
            authorizationState: locationAuthorizationState
        ) {
            locationPrimedIdentities.insert(identity)
            presentedIdentity = identity
            presentedPrimer = .location
        }
    }

    /// Offered after the person answers a question or sends a drawing, while
    /// iOS has not asked about notifications yet. After an answer the first ask
    /// is the question time step, since a daily reminder is what the person
    /// would get. While iOS has not asked, a reminder time is rarely on yet (set
    /// on another phone or in Settings), and the step then lets them pick again.
    /// After "Not now" one more ask is left. It waits for a later day, when the
    /// person answers a daily question before their partner, so the partner's
    /// answer is what they would hear about. The day is the phone's calendar day.
    func presentNotificationPrimerIfNeeded(
        identity: LocationIdentity,
        share: PartnerShare,
        pushAuthorization: any PushAuthorizationProviding,
        now: Date = .now
    ) async {
        if let presentedIdentity, presentedIdentity != identity {
            dismiss()
        }

        guard identity.currentUserID != nil,
              identity.coupleID != nil,
              presentedPrimer == nil,
              let primer = duePushPrimer(share: share, now: now),
              !pushPrimed.contains(PushPrimed(identity: identity, primer: primer))
        else {
            return
        }

        evaluationGeneration &+= 1
        let activeEvaluationGeneration = evaluationGeneration
        let interaction = AppInteraction.generation
        let isNotDetermined = await pushAuthorization.isNotDetermined()

        guard !Task.isCancelled, AppInteraction.generation == interaction,
              activeEvaluationGeneration == evaluationGeneration,
              presentedPrimer == nil,
              duePushPrimer(share: share, now: now) == primer,
              !pushPrimed.contains(PushPrimed(identity: identity, primer: primer))
        else {
            return
        }

        if isNotDetermined {
            pushPrimed.insert(PushPrimed(identity: identity, primer: primer))
            presentedIdentity = identity
            presentedPrimer = primer == .notifications && share != .drawing ? .questionTime : primer
            // The second ask counts once it is on screen, so it can never show twice.
            if primer == .notificationsWhileWaiting {
                pushPrimerStore.markFinished()
            }
        } else {
            // A prior system choice makes both asks irrelevant on every paired
            // transition on this installation.
            pushPrimerStore.markFinished()
        }
    }

    private func duePushPrimer(share: PartnerShare, now: Date) -> Primer? {
        switch pushPrimerStore.progress() {
        case .notAsked:
            return .notifications
        case let .declinedFirstAsk(declinedAt):
            guard share == .answer(awaitsPartner: true),
                  !Calendar.current.isDate(declinedAt, inSameDayAs: now)
            else {
                return nil
            }
            return .notificationsWhileWaiting
        case .finished:
            return nil
        }
    }

    private func shouldPresentLocationPrimer(
        ownerUserID: UUID,
        coupleID: UUID,
        sharingEnabled: Bool,
        authorizationState: ForegroundLocationAuthorizationState
    ) -> Bool {
        if authorizationState == .denied {
            // iOS will not show its prompt again, so an automatic primer with a
            // Share action cannot succeed. Settings remains the recovery path.
            locationPrimerStore.markResponded(
                ownerUserID: ownerUserID,
                coupleID: coupleID
            )
            return false
        }

        if sharingEnabled, authorizationState != .notDetermined {
            locationPrimerStore.markResponded(
                ownerUserID: ownerUserID,
                coupleID: coupleID
            )
            return false
        }

        return !locationPrimerStore.hasResponded(
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
    }

    func markLocationResponded(identity: LocationIdentity) {
        guard let ownerUserID = identity.currentUserID,
              let coupleID = identity.coupleID
        else {
            return
        }

        locationPrimerStore.markResponded(
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
    }

    /// Shows the ending once the person has read both partners' first answers, in place of
    /// the first notification ask. It asks question time while iOS has not asked about
    /// notifications.
    func presentFirstDayEnding(
        identity: LocationIdentity,
        closesFirstDay: Bool,
        pushAuthorization: any PushAuthorizationProviding
    ) async {
        if let presentedIdentity, presentedIdentity != identity {
            dismiss()
        }
        guard presentedPrimer == nil else {
            return
        }
        evaluationGeneration &+= 1
        let activeEvaluationGeneration = evaluationGeneration
        let isNotDetermined = await pushAuthorization.isNotDetermined()
        guard !Task.isCancelled,
              activeEvaluationGeneration == evaluationGeneration,
              presentedPrimer == nil
        else {
            return
        }
        let asksQuestionTime = isNotDetermined && pushPrimerStore.progress() == .notAsked
        if asksQuestionTime {
            pushPrimed.insert(PushPrimed(identity: identity, primer: .notifications))
        }
        presentedIdentity = identity
        endingClosesFirstDay = closesFirstDay
        presentedPrimer = asksQuestionTime ? .firstDayEndingQuestionTime : .firstDayEnding
    }

    /// "Not now" on the question time counts as "Not now" on the first notification
    /// ask, unless the system closed the sheet (`recordsDecline` false). A saved time
    /// has already asked iOS (`QuestionTimeModel.save`).
    func finishFirstDayEnding(savedQuestionTime: Bool, recordsDecline: Bool = true) {
        guard presentedPrimer?.isFirstDayEnding == true else {
            return
        }
        if presentedPrimer == .firstDayEndingQuestionTime, !savedQuestionTime, recordsDecline {
            markPushDeclined()
        }
        dismiss()
        if endingClosesFirstDay { spotlightFirstSteps() }
    }

    /// Onboarding hands over to Us, which points at the things to try or opens on the partner.
    func spotlightFirstSteps(afterCheckFor couple: UUID? = nil, place: FirstStepsLanding.Place = .thingsToTry) {
        spotlight = couple.map { .afterCheck($0, place) } ?? .shown(FirstStepsLanding(place: place))
    }

    /// The card's brief highlight starts when Us can actually open.
    func resumeFirstSteps(for couple: UUID?) {
        guard let couple else {
            spotlight = nil
            return
        }
        guard case let .afterCheck(expected, place) = spotlight else { return }
        spotlight = expected == couple ? .shown(FirstStepsLanding(place: place)) : nil
    }

    func markPushDeclined(at date: Date = .now) {
        pushPrimerStore.markDeclinedFirstAsk(at: date)
    }

    func markPushFinished() {
        pushPrimerStore.markFinished()
    }

    func dismiss() {
        evaluationGeneration &+= 1
        presentedPrimer = nil
        presentedIdentity = nil
    }
}
