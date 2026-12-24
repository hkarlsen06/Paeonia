import Foundation

/// Decides when the one-time pairing celebration, and the first day sequence
/// that follows it, cover the paired screen. `RootViewModel` owns one and feeds
/// it every committed access resolution. Only someone who joined with the partner's
/// code gets the first day sequence, which ends on today's question. Their first day
/// is over once that question closes. The person who started the couple made their
/// gifts before the paywall, so their first day ends when they dismiss the
/// celebration, and they land on Home. After a restore brings a couple back, the same
/// celebration plays once more as a reunion, without the first day.
struct RootPairingCelebrationState {
    /// Where an unfinished first day is.
    enum FirstDayStage: Equatable {
        /// The first day sequence covers the paired screen.
        case sequence
        /// The sequence ended, and today's question is open, to be answered.
        case question
    }

    private let store: any PairingCelebrationStoring

    /// The celebration covers the paired screen until the user dismisses it.
    private(set) var isPresented = false
    /// The presented celebration should still play its intro. Cleared once the
    /// celebration claims it, so a recreated view cannot replay it.
    private(set) var playsIntro = false
    /// Nil when there is no first day on screen. It starts when the celebration is
    /// dismissed and ends when today's question closes. An app kill in between brings
    /// back the sequence on the next launch, which ends on the question again.
    private(set) var firstDay: FirstDayStage?
    /// The presented celebration is for a couple that came back through a restore.
    /// Dismissing it leads to Home, not to the first day sequence.
    private(set) var isReunion = false

    init(store: any PairingCelebrationStoring) {
        self.store = store
    }

    /// The first day sequence covers the paired screen.
    var isFirstDayPresented: Bool {
        firstDay == .sequence
    }

    /// Dismissing the celebration leads to the first day sequence.
    func leadsToFirstDay(_ resolution: AccessRouteResolution?) -> Bool {
        !isReunion && resolution?.acceptedInvite == true
    }

    mutating func consumeIntro() {
        playsIntro = false
    }

    /// Ends the celebration and starts the first day sequence for someone who joined.
    /// The person who started the couple and a reunion end on Home.
    mutating func dismiss(currentResolution: AccessRouteResolution?) {
        guard isPresented, let currentResolution, let coupleID = currentResolution.activeCoupleID else { return }
        if isReunion {
            if let reunion = currentResolution.dueReunionCelebration {
                store.markReunionCelebrationSeen(reunion)
            }
            clear()
            return
        }
        playsIntro = false
        isPresented = false
        store.markCelebrationSeen(forCoupleID: coupleID)
        if leadsToFirstDay(currentResolution) {
            firstDay = .sequence
            startProgressIfNeeded(forCoupleID: coupleID)
        } else {
            saveFirstDayFinished(forCoupleID: coupleID)
        }
    }

    /// The sequence's steps are over, and today's question opens in their place. The
    /// first day is not finished until the question closes.
    mutating func endFirstDaySequence() {
        guard firstDay == .sequence else {
            return
        }
        firstDay = .question
    }

    /// Today's question closed after the sequence, so the first day is over for good.
    mutating func finishFirstDay(currentResolution: AccessRouteResolution?) {
        guard firstDay == .question else {
            return
        }
        firstDay = nil
        if let coupleID = currentResolution?.activeCoupleID {
            saveFirstDayFinished(forCoupleID: coupleID)
        }
    }

    mutating func clear() {
        playsIntro = false
        isPresented = false
        firstDay = nil
        isReunion = false
    }

    /// Applies a committed access resolution. A person the server says finished
    /// the first day sequence in this couple sees neither, so signing back in or a
    /// new phone lands on Home. Otherwise a couple this phone has not celebrated shows
    /// the celebration with its intro, whether it just linked or the app opened into
    /// it, and a couple whose first day sequence was cut short shows the sequence
    /// again. The phone keys all of it by couple, so two people who end a relationship
    /// and start fresh together get a new celebration and a new first day.
    ///
    /// A couple that came back through a restore shows the celebration with its
    /// intro until this person dismisses it on any phone. The server keeps it due
    /// until then, so signing out or a new phone never shows it twice.
    mutating func update(for resolution: AccessRouteResolution) {
        guard resolution.route == .paired, let coupleID = resolution.activeCoupleID else {
            clear()
            return
        }

        if updateReunion(for: resolution) {
            return
        }

        guard !resolution.hasFinishedFirstDay else {
            clear()
            return
        }

        if isPresented || firstDay != nil {
            return
        }

        let hasSeen = store.hasSeenCelebration(forCoupleID: coupleID)
        playsIntro = !hasSeen
        isPresented = !hasSeen
        if hasSeen, store.postPairingProgress(forCoupleID: coupleID)?.isFinished == false {
            firstDay = .sequence
        }
    }

    /// Shows the reunion celebration while it is due and this phone has not
    /// dismissed it, and ends it once it is no longer due. True while it shows.
    private mutating func updateReunion(for resolution: AccessRouteResolution) -> Bool {
        guard let reunion = resolution.dueReunionCelebration,
              !store.hasSeenReunionCelebration(reunion)
        else {
            if isReunion {
                clear()
            }
            return false
        }
        if !(isPresented && isReunion) {
            clear()
            playsIntro = true
            isPresented = true
            isReunion = true
        }
        return true
    }

    /// This phone finished the couple's first day sequence and the server has not
    /// recorded it yet, for example because the phone was offline when it ended.
    func needsFirstDayRecorded(for resolution: AccessRouteResolution) -> Bool {
        guard resolution.route == .paired,
              !resolution.hasFinishedFirstDay,
              let coupleID = resolution.activeCoupleID
        else {
            return false
        }
        return store.postPairingProgress(forCoupleID: coupleID)?.isFinished == true
    }

    /// This phone dismissed the reunion celebration and the server has not recorded
    /// it yet. The reunion to record, or nil.
    func reunionToRecord(for resolution: AccessRouteResolution) -> ReunionCelebration? {
        guard let reunion = resolution.dueReunionCelebration,
              store.hasSeenReunionCelebration(reunion)
        else {
            return nil
        }
        return reunion
    }

    private func saveFirstDayFinished(forCoupleID coupleID: UUID) {
        var progress = store.postPairingProgress(forCoupleID: coupleID) ?? PostPairingProgress(awaitsFirstFlower: true)
        progress.isFinished = true
        store.savePostPairingProgress(progress, forCoupleID: coupleID)
    }

    private func startProgressIfNeeded(forCoupleID coupleID: UUID) {
        guard store.postPairingProgress(forCoupleID: coupleID) == nil else {
            return
        }
        store.savePostPairingProgress(PostPairingProgress(awaitsFirstFlower: true), forCoupleID: coupleID)
    }
}
