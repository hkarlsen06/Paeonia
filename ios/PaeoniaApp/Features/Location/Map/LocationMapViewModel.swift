import Foundation
import Observation

@Observable
final class LocationMapViewModel {
    enum Notice: Equatable {
        case saveFailed
        case permissionDenied
        case locationUnavailable
        case turnedOffElsewhere
    }

    enum LocationOperationAbort: Error {
        /// The account or couple changed, or a newer sharing choice replaced
        /// this operation. Whatever replaced it decides what gets stored.
        case superseded
    }

    enum LocationOperationKind {
        case sharingChange
        case refresh
    }

    private struct LocationOperation {
        let id: UUID
        let kind: LocationOperationKind
    }

    let visibilityStore: any LocationVisibilitySnapshotPersisting
    let ownLocationStore: any OwnLocationSnapshotPersisting
    let pendingOperationStore: any PendingSyncOperationPersisting
    let operationProvider: any SyncClientOperationProviding
    let locationCapture: any ForegroundLocationCapturing
    let encoder = JSONEncoder()
    private var localChangeSyncHandler: (@MainActor () async -> Void)?

    private(set) var identity = LocationIdentity(currentUserID: nil, coupleID: nil)
    private var reloadGeneration = 0
    private var activeOperation: LocationOperation?
    private var storeChangesTask: Task<Void, Never>?
    private var reloadsInFlight = 0
    private var storeChangedDuringReload = false
    private var locatingCount = 0
    /// The last lookup of this phone's location found nothing.
    private var lastLookupFailed = false
    /// The last stored state, kept so a permission or "finding you" change can
    /// redraw the map card without another store read.
    private(set) var loadedVisibility: LocationVisibilitySnapshot?
    private var loadedOwnLocation: OwnLocationSnapshot?
    /// How far the first read of the stored snapshots got.
    private enum Readiness {
        case loading
        /// The store could not be read. The controls still work offline.
        case loadFailed
        case loaded
    }

    private var readiness = Readiness.loading
    /// The couple's first answer from the server came in while this view model watched,
    /// as right after pairing or bringing the couple back. A partner who shares then
    /// has a phone that is sending its first place, so the map waits for it until this
    /// time before it says the partner has not opened Paeonia yet.
    private var partnerLocationDue: Date?
    /// Sharing was just turned on here (`setSharingEnabled`). Until the map can show both
    /// places, or the partner's place is overdue, the card keeps its prompt with the button
    /// busy, then says it is finding you. It does not pass through the states in between.
    private enum SharingStart {
        case tapped
        case findingYou
    }

    private var sharingStart: SharingStart? {
        didSet { publishMapState() }
    }
    @ObservationIgnored private var findingYouTask: Task<Void, Never>?
    static let findingYouDelay: Duration = .seconds(1)
    @ObservationIgnored private var partnerLocationDueTask: Task<Void, Never>?
    static let partnerLocationGrace: TimeInterval = 5
    private var hasLoadedSnapshots: Bool { readiness == .loaded }
    @ObservationIgnored var pauseExpiryTask: Task<Void, Never>?

    private(set) var mapState: CoupleMapState = .loading
    /// Whether the partner has sharing on, paused or not. Nil until this couple's state is read, so
    /// the first read never looks like the partner turning it on.
    var partnerSharesLocation: Bool? { loadedVisibility?.partnerSharingEnabled }
    var isPresentationReady: Bool { readiness != .loading }
    private(set) var sharingEnabled = false
    private(set) var locationRemoval: RemovalStatus?
    /// When your pause ends, while sharing is on but paused. The partner never gets this time.
    /// Only `trackPause` (in `LocationMapViewModel+Pause.swift`) sets it.
    var pausedUntil: Date?
    /// The server refuses a location taken at or before this moment: a pause's end, or when
    /// sharing was turned off or a pause was ended early. Each lookup asks iOS for a newer one.
    /// A refused location takes your own pin off the map, and the map then waited with no
    /// lookup to bring it back.
    @ObservationIgnored var locationsRefusedThrough: Date?
    /// The settings switch can be used: the first read finished, or the person
    /// already made a choice.
    var isSharingLoaded: Bool { isPresentationReady || hasResolvedSharingPreference }
    private(set) var hasResolvedSharingPreference = false
    /// The choice that turned sharing on here, until the server has answered it.
    @ObservationIgnored var unansweredOn: UUID?
    private(set) var notice: Notice?
    /// iOS location permission as of the last check. Stored so SwiftUI can
    /// follow it; refreshed on every reload, refresh, and sharing change.
    private(set) var authorizationState: ForegroundLocationAuthorizationState = .notDetermined

    /// True while a sharing choice is being saved. The settings switch stays
    /// disabled so a second flip cannot be dropped halfway.
    var isUpdatingSharing: Bool {
        activeOperation?.kind == .sharingChange
    }

    /// Sharing is on and paused, and the pause has not reached its time on this
    /// phone's clock. Nothing is sent meanwhile.
    var isSharingPaused: Bool {
        sharingEnabled && (pausedUntil ?? .distantPast) > Date()
    }

    init(
        visibilityStore: (any LocationVisibilitySnapshotPersisting)? = nil,
        ownLocationStore: (any OwnLocationSnapshotPersisting)? = nil,
        pendingOperationStore: (any PendingSyncOperationPersisting)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        locationCapture: (any ForegroundLocationCapturing)? = nil
    ) {
        let defaultStores = Self.makeDefaultStores(
            needsVisibilityStore: visibilityStore == nil,
            needsOwnLocationStore: ownLocationStore == nil,
            needsPendingOperationStore: pendingOperationStore == nil
        )
        self.visibilityStore = visibilityStore
            ?? defaultStores?.visibilityStore
            ?? InMemoryLocationVisibilityRepository()
        self.ownLocationStore = ownLocationStore
            ?? defaultStores?.ownLocationStore
            ?? InMemoryOwnLocationSnapshotRepository()
        self.pendingOperationStore = pendingOperationStore
            ?? defaultStores?.pendingOperationStore
            ?? InMemoryPendingSyncOperationRepository()
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.locationCapture = locationCapture ?? ForegroundLocationCaptureService()
        authorizationState = self.locationCapture.authorizationState
    }

    func configure(identity: LocationIdentity) async {
        observeStoreChanges()
        guard self.identity != identity else {
            await reload()
            return
        }

        // The suspended request belongs to the previous account/couple. Its
        // identity checks prevent it from committing when it resumes, while the
        // token comparison in `defer` prevents it from clearing a newer request.
        activeOperation = nil
        self.identity = identity
        reloadGeneration &+= 1
        resetPresentation()
        notice = nil
        await reload()
    }

    /// Re-reads the store whenever the live feed or a local write changes the
    /// partner's location state or our own location. Starts once and stops when
    /// the view model is gone.
    private func observeStoreChanges() {
        guard storeChangesTask == nil else { return }
        let changes = LocalStoreChanges.changes(in: .locationVisibility, .ownLocation, .pendingOperations)
        storeChangesTask = Task { [weak self] in
            for await change in changes {
                guard let self else { return }
                guard change.ownerUserID == identity.currentUserID else { continue }
                if change.domain == .pendingOperations, locationRemoval != .pending { continue }
                await reloadAfterStoreChange()
            }
        }
    }

    /// A store change must not cancel a reload that a caller is awaiting, or that
    /// caller returns before the state is set. It queues one more reload instead.
    private func reloadAfterStoreChange() async {
        if reloadsInFlight > 0 {
            storeChangedDuringReload = true
        } else {
            await reload()
        }
    }

    func setLocalChangeSyncHandler(_ handler: (@MainActor () async -> Void)?) {
        localChangeSyncHandler = handler
    }

    func reload() async {
        reloadsInFlight += 1
        await performReload()
        reloadsInFlight -= 1
        if reloadsInFlight == 0, storeChangedDuringReload {
            storeChangedDuringReload = false
            await reload()
        }
    }

    private func performReload() async {
        reloadGeneration &+= 1
        let activeReloadGeneration = reloadGeneration
        let requestedIdentity = identity

        refreshAuthorizationState()
        guard let currentUserID = requestedIdentity.currentUserID,
              let coupleID = requestedIdentity.coupleID
        else {
            resetPresentation()
            return
        }

        do {
            let visibility = try await visibilityStore.load(ownerUserID: currentUserID, coupleID: coupleID)
            let ownLocation = try await ownLocationStore.load(ownerUserID: currentUserID, coupleID: coupleID)
            let removal = await removalStatus(for: visibility)
            let queuedOn = readiness == .loading ? await queuedOn(for: visibility) : nil
            guard identity == requestedIdentity,
                  reloadGeneration == activeReloadGeneration
            else {
                return
            }

            if !isUpdatingSharing || visibility?.viewerSharingEnabled == sharingEnabled {
                locationRemoval = removal
            }
            unansweredOn = unansweredOn ?? queuedOn
            applyLoaded(visibility: visibility, ownLocation: ownLocation)
        } catch {
            guard identity == requestedIdentity,
                  reloadGeneration == activeReloadGeneration
            else {
                return
            }

            readiness = .loadFailed
            mapState = .partnerUnknown(.unknown("local_load_failed"))
            // Local-first controls remain available offline. Automatic priming
            // uses the separate resolved flag and stays quiet until a cached or
            // server snapshot establishes the actual preference.
            hasResolvedSharingPreference = false
        }
    }

    private func resetPresentation() {
        partnerLocationDue = nil
        partnerLocationDueTask?.cancel()
        loadedVisibility = nil
        loadedOwnLocation = nil
        readiness = .loading
        endSharingStart()
        lastLookupFailed = false
        mapState = .loading
        sharingEnabled = false
        locationRemoval = nil
        trackPause(until: nil)
        locationsRefusedThrough = nil
        hasResolvedSharingPreference = false
        unansweredOn = nil
    }

    private func applyLoaded(visibility: LocationVisibilitySnapshot?, ownLocation: OwnLocationSnapshot?) {
        // Keep an in-flight opt-in/opt-out stable while a scene-activation
        // reload runs behind the system location sheet.
        if !isUpdatingSharing {
            sharingEnabled = visibility?.viewerSharingEnabled ?? false
            trackPause(until: visibility?.pausedUntil(at: Date()))
            noticeAnswer(in: visibility)
        }
        hasResolvedSharingPreference = visibility != nil
        if visibility != nil, loadedVisibility == nil, readiness == .loaded {
            expectPartnerLocation(until: Date().addingTimeInterval(Self.partnerLocationGrace))
        }
        loadedVisibility = visibility
        loadedOwnLocation = ownLocation
        readiness = .loaded
        publishMapState()
    }

    /// The person's other phone can have turned sharing off after they turned it on here.
    private func noticeAnswer(in visibility: LocationVisibilitySnapshot?) {
        guard let unansweredOn, let visibility else { return }
        if !visibility.viewerSharingEnabled {
            self.unansweredOn = nil
            endSharingStart()
            show(.turnedOffElsewhere)
        } else if visibility.viewerChoiceOperationID == unansweredOn {
            self.unansweredOn = nil
        }
    }

    func promptForCurrentLocation() async {
        guard activeOperation == nil else { return }

        if isSharingPaused {
            await resumeSharing()
        } else if sharingEnabled {
            await refreshOwnLocationIfSharingEnabled(source: .manualRefresh)
        } else {
            await setSharingEnabled(true)
        }
    }

    func dismissNotice() {
        notice = nil
    }

    func refreshAuthorizationState() {
        let state = locationCapture.authorizationState
        guard state != authorizationState else { return }
        authorizationState = state
        publishMapState()
    }

    private func publishMapState() {
        guard hasLoadedSnapshots else { return }
        if locationRemoval == .pending, !sharingEnabled {
            mapState = .removingLocation
            return
        }
        let state = Self.resolveMapState(
            visibility: loadedVisibility,
            ownLocation: loadedOwnLocation,
            authorization: authorizationState,
            isLocating: locatingCount > 0 || sharingStart != nil,
            lastLookupFailed: lastLookupFailed,
            // While sharing starts, the partner's place is on its way until the start ends.
            partnerLocationDue: sharingStart == nil ? partnerLocationDue : .distantFuture
        )
        mapState = state == .locatingCurrent && sharingStart == .tapped ? .startingToShare : state
    }

    /// Shows the waiting notice at `due` if the partner's place has not come by then.
    private func expectPartnerLocation(until due: Date) {
        partnerLocationDue = due
        partnerLocationDueTask?.cancel()
        partnerLocationDueTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow))
            guard !Task.isCancelled, let self else { return }
            partnerLocationDue = nil
            endSharingStart()
            publishMapState()
        }
    }

    func syncAfterLocalChange() async {
        await localChangeSyncHandler?()
    }
}

// MARK: Turning sharing on

extension LocationMapViewModel {
    /// Sharing was just turned on and saved. The server sends the partner's place a moment
    /// after it hears that you share, so the card keeps finding you until then. Without a
    /// place of your own, it says so at once.
    func waitForPartnerLocationAfterTurningSharingOn() {
        if lastLookupFailed {
            endSharingStart()
        } else {
            expectPartnerLocation(until: Date().addingTimeInterval(Self.partnerLocationGrace))
        }
    }

    private func startSharingStart() {
        findingYouTask?.cancel()
        sharingStart = .tapped
        findingYouTask = Task { [weak self] in
            try? await Task.sleep(for: Self.findingYouDelay)
            guard !Task.isCancelled, let self, sharingStart == .tapped else { return }
            sharingStart = .findingYou
        }
    }

    private func endSharingStart() {
        findingYouTask?.cancel()
        sharingStart = nil
    }
}

// MARK: Operations and shared helpers

extension LocationMapViewModel {
    /// Starts an operation, or returns nil when it must not run now. A sharing
    /// choice replaces a running refresh: turning sharing off must never wait
    /// for (or be dropped behind) a GPS fix, and the replaced refresh stops
    /// before it writes anything.
    func beginOperation(_ kind: LocationOperationKind) -> UUID? {
        if let activeOperation {
            guard kind == .sharingChange, activeOperation.kind == .refresh else {
                return nil
            }
        }
        let operation = LocationOperation(id: UUID(), kind: kind)
        activeOperation = operation
        return operation.id
    }

    func finishOperation(_ operationID: UUID) {
        if activeOperation?.id == operationID {
            activeOperation = nil
        }
    }

    func requireCurrent(_ operationID: UUID, identity expectedIdentity: LocationIdentity) throws {
        guard identity == expectedIdentity, activeOperation?.id == operationID else {
            throw LocationOperationAbort.superseded
        }
    }

    func captureCurrentLocation() async throws -> LocationPoint {
        locatingCount += 1
        publishMapState()
        var found = false
        defer {
            locatingCount -= 1
            lastLookupFailed = !found
            refreshAuthorizationState()
            publishMapState()
        }
        let location = if let locationsRefusedThrough {
            try await locationCapture.captureLocation(takenAfter: locationsRefusedThrough)
        } else {
            try await locationCapture.captureCurrentLocation()
        }
        found = true
        return location
    }

    func notice(for error: any Error) -> Notice {
        if let locationError = error as? ForegroundLocationCaptureError {
            switch locationError {
            case .authorizationDenied:
                return .permissionDenied
            case .unavailable:
                return .locationUnavailable
            }
        }

        return .saveFailed
    }

    /// Shows a sharing choice before it is saved, so the switch follows the tap.
    func showSharingChoice(_ enabled: Bool) {
        sharingEnabled = enabled
        locationRemoval = enabled ? nil : .pending
        hasResolvedSharingPreference = true
        if enabled {
            startSharingStart()
        } else {
            endSharingStart()
        }
    }

    /// Puts the switch back after a sharing choice could not be saved.
    func restoreSharingValue(_ enabled: Bool) {
        sharingEnabled = enabled
        endSharingStart()
    }

    func show(_ newNotice: Notice) {
        notice = newNotice
    }
}

extension LocationMapViewModel {
    private struct DefaultStores {
        let visibilityStore: any LocationVisibilitySnapshotPersisting
        let ownLocationStore: any OwnLocationSnapshotPersisting
        let pendingOperationStore: any PendingSyncOperationPersisting
    }

    private static func makeDefaultStores(
        needsVisibilityStore: Bool,
        needsOwnLocationStore: Bool,
        needsPendingOperationStore: Bool
    ) -> DefaultStores? {
        guard needsVisibilityStore || needsOwnLocationStore || needsPendingOperationStore else {
            return nil
        }

        let localStore = PaeoniaLocalStore.shared
        return DefaultStores(
            visibilityStore: SwiftDataLocationVisibilityRepository(container: localStore.container),
            ownLocationStore: SwiftDataOwnLocationSnapshotRepository(container: localStore.container),
            pendingOperationStore: SwiftDataPendingSyncOperationRepository(container: localStore.container)
        )
    }
}

extension LocationMapViewModel {
    /// The map can preview this phone's pending update. Only a confirmed fix and a visible
    /// partner in the same unlocked relationship can suggest a visit. Nothing is recorded.
    func nearbyVisitExpiry(
        userID: UUID?, coupleID: UUID?, partnerID: UUID?,
        at now: Date = .now, encryption: PaeoniaEncryption = .shared
    ) -> Date? {
        guard authorizationState == .authorized, sharingEnabled, !isUpdatingSharing,
              (pausedUntil ?? .distantPast) <= now,
              identity == LocationIdentity(currentUserID: userID, coupleID: coupleID),
              let me = try? encryption.requireIdentity(), me.userID == userID,
              me.coupleID == coupleID, me.partnerID == partnerID else { return nil }
        return Self.nearbyVisitExpiry(
            on: mapState, visibility: loadedVisibility, own: loadedOwnLocation, for: me, at: now
        )
    }

    static func nearbyVisitExpiry(
        on map: CoupleMapState, visibility: LocationVisibilitySnapshot?, own: OwnLocationSnapshot?,
        for me: EncryptionIdentity, at now: Date
    ) -> Date? {
        guard let couple = me.coupleID, let other = me.partnerID, other != me.userID, me.epochID != nil,
              let visibility, visibility.coupleID == couple, visibility.ownerUserID == me.userID,
              visibility.viewerUserID == me.userID, visibility.partnerUserID == other,
              visibility.visibilityState == .visible, visibility.viewerSharingEnabled, visibility.partnerSharingEnabled,
              visibility.pausedUntil(at: now) == nil, !visibility.partnerLocationIsStale,
              let own, own.coupleID == couple, own.ownerUserID == me.userID, own.pendingOperationID == nil,
              case let .ready(current, partner, stale) = map,
              current == own.location, partner == visibility.partnerLocation else { return nil }
        guard CoupleMapFraming.areTogether(
            current: current.coordinate, partner: partner.coordinate, partnerIsStale: stale
        ), let mine = Int64(exactly: (current.capturedAt.timeIntervalSince1970 * 1_000).rounded()),
           let theirs = Int64(exactly: (partner.capturedAt.timeIntervalSince1970 * 1_000).rounded())
        else { return nil }
        return LocationProtection.meetingFixExpiry(
            author: (current.accuracyMeters, mine), partner: (partner.accuracyMeters, theirs), at: now
        )
    }
}
