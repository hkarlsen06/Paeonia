import AVFoundation
import Foundation
import Intents
import OSLog
import UIKit

extension CallCenter {
    /// The app's one call center. The app delegate creates it at launch, so PushKit and the system
    /// call UI are ready before any screen exists, even when signed out.
    static let shared: CallCenter = {
        #if targetEnvironment(simulator)
        let engine = CallEngine(system: SimulatorCallSystem())
        #else
        let engine = CallEngine(system: LiveCommunicationCallSystem())
        #endif
        let center = CallCenter(engine: engine)
        engine.center = center
        if !PaeoniaApp.isHostingUnitTests {
            engine.start()
        }
        return center
    }()

    /// A call back from the Phone app's Recents, or a call asked of Siri, which iOS hands over as
    /// a user activity (`CallBack`). It leaves a start request, so it goes through `CallStarter`
    /// like the phone buttons, night question included. Any other activity does nothing.
    func continueCall(from activity: NSUserActivity) {
        guard let callBack = CallBack(activityType: activity.activityType, intent: activity.interaction?.intent)
        else { return }
        let type = activity.activityType
        let state = UIApplication.shared.applicationState.rawValue
        CallStartRequests.log.notice(
            """
            call back from Recents or Siri: type=\(type, privacy: .public), video=\(callBack.video), \
            has handle=\(callBack.handle != nil), has contact=\(callBack.contactID != nil), app state=\(state)
            """)
        leaveCallBack(video: callBack.video, handle: callBack.handle, contactID: callBack.contactID)
    }

    func leaveCallBack(video: Bool, handle: String?, contactID: String? = nil) {
        CallStartRequests.shared.leave(
            CallStartRequest(video: video, source: .recents(handle: handle, contactID: contactID)))
    }

    /// Starts the `calls:get_live_call` subscription once the app's live sync is active, avoiding
    /// eager Convex WebSocket creation during cold launch.
    func startWatchingLiveCallsIfNeeded() {
        (engine as? CallEngine)?.startWatchingLiveCallsIfNeeded()
    }

    /// Ends the call on this phone and on the server before sign-out, account deletion or the end
    /// of the relationship takes the sign-in or the partner away.
    func endCallForLeaving() async {
        await (engine as? CallEngine)?.endForLeaving()
    }

    /// Ends the call while iOS closes the app, such as when the person swipes it away.
    func endCallBeforeTermination() {
        (engine as? CallEngine)?.endBeforeTermination()
    }
}

/// Runs calls with the partner: the system call UI (`CallSystem`), VoIP pushes, the
/// server's call row, call setup over the relay, and the WebRTC media. `CallMachine` decides
/// every phase change. This class carries out what it asks and publishes the result in
/// `CallCenter.session`. `docs/features/calling.md` has the design.
final class CallEngine {
    /// How long the call screen shows why a call ended.
    static let endedLinger: Duration = .seconds(2)
    /// How long an ended screen that offers something stays (`CallSession.holdsEndedScreen`), such as
    /// Call again, Voice message and Video after no answer, or Open Settings, unless the person acts
    /// or swipes it away first.
    static let noAnswerLinger: Duration = .seconds(60)
    /// How long `releaseAudio(of:)` waits for the system to let go of an ended call's audio.
    static let audioReleaseLimit: Duration = .seconds(3)
    static let heartbeatInterval: Duration = .seconds(25)
    /// A heartbeat that takes longer is dropped, so the next one goes out on time.
    static let heartbeatTimeout: Duration = .seconds(5)
    /// How long leaving the account or the relationship waits for the server to hear the call end.
    static let leavingTimeout: Duration = .seconds(4)
    /// The local ring timer fires this long after the server's deadline, which the live query
    /// normally reports first.
    static let ringGrace: TimeInterval = 5
    static let ringWatchInterval: Duration = .seconds(2)

    weak var center: CallCenter?
    let backend = CallBackend()
    let deviceID = CallDeviceID.current
    let system: any CallSystem
    let partnerCameraFeeds = CallCameraFeeds()
    let localCameraFeeds = CallCameraFeeds()
    let partnerScreen = CallVideoFeed(historySide: CallMotion.longerSide)
    let sounds = CallSoundPlayer()
    private(set) lazy var pictureInPicture = makePictureInPicture()
    var run: CallRun?
    /// Calls that rang on this phone in this run of the app. The push and the live query can both
    /// announce one call, and only the first counts.
    var reportedCallIDs: Set<UUID> = []
    /// Calls that ended on this phone, so a late push for one is reported and ended at once.
    var finishedCallIDs: Set<UUID> = []
    /// The newest `calls:get_live_call` result, so the call to rejoin can be worked out again when
    /// a run ends without a new one.
    var latestLiveCall: LiveCall?
    var partnerTimeZoneRefresh: Task<Void, Never>?
    /// True once `followCallContext` or `refreshCallContext` has resolved, even when the partner
    /// does not share their time zone (so `partnerTimeZone()` returns `nil` immediately instead of waiting 1.5 s).
    var hasLoadedPartnerTimeZone = false
    var liveCallsTask: Task<Void, Never>?
    /// How big this phone shows each camera (`setCamerasShown`). Small until the call's overlay
    /// says otherwise, because nothing shows a camera before it does.
    var camerasShown = CallCamerasShown.small
    /// This screen's shapes, kept to tell a media session made after the call screen said them.
    var screenShapes = CallScreenShapes.fallback
    var framingBySurface: [CallVideoSurface: CallCameraFraming] = [:]
    /// How long both have been muted before the call offers the quiet screen. A test makes it short.
    var quietOfferDelay = Duration.seconds(120)

    /// This person's pair waits on the stage for the partner's `camera` message after giving way
    /// (`CallSession.ownPairGivingWay`): as long as the partner's second camera may take to its first
    /// frame, and a slow round trip through the relay.
    static let ownPairWait = CallCameras.firstFrameDeadline + .seconds(1)
    private var pushRegistry: CallPushRegistry?
    private var routeObserver: (any NSObjectProtocol)?
    private var proximityObserver: (any NSObjectProtocol)?
    private var screenshotObserver: (any NSObjectProtocol)?
    private var interruptionObservers: [any NSObjectProtocol] = []
    private var audioRestartObserver: (any NSObjectProtocol)?
    /// Clears an ended call's screen after it has shown for a while (`CallEngine+Ending.swift`).
    var clearTask: Task<Void, Never>?
    /// Gives the audio session back to the app once the system let go of an ended call's audio.
    var audioRestore: Task<Void, Never>?

    init(system: any CallSystem) {
        self.system = system
    }

    func start() {
        CallAudio.configureAtLaunch(sounds: sounds)
        system.start(delegate: self)
        let ownCameras = CallCameraLane.allCases.map { localCameraFeeds.lanes[$0] }
        partnerScreen.followers = ownCameras
        for lane in CallCameraLane.allCases {
            let partner = partnerCameraFeeds.lanes[lane]
            partner.followers = ownCameras
            partner.onFrameSize = { [weak self] size in self?.partnerVideoSizeChanged(size, on: lane) }
            partner.onRunFrame = { [weak self] in self?.partnerRunFrameShown(on: lane) }
            partner.onStallChange = { [weak self] isStalled in self?.partnerVideoStallChanged(isStalled, on: lane) }
            let local = localCameraFeeds.lanes[lane]
            local.onFrameSize = { [weak self] size in self?.localVideoSizeChanged(size, on: lane) }
        }
        partnerScreen.onFrameSize = { [weak self] size in self?.partnerScreenSizeChanged(size) }
        partnerScreen.onStallChange = { [weak self] isStalled in self?.partnerScreenStallChanged(isStalled) }
        pushRegistry = CallPushRegistry(
            onToken: { token in
                Task { await PushRegistrationServiceFactory.shared.updateVoIPPushToken(token) }
            },
            onPush: { [weak self] ring, mustReport, completion in
                guard let self else { return completion() }
                receivePush(ring, mustReport: mustReport, completion: completion)
            }
        )
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAudioRoute() }
        }
        proximityObserver = observeProximity()
        screenshotObserver = observeScreenshots()
        interruptionObservers = observeAudioInterruptions()
        audioRestartObserver = rebuildAudioAfterServiceRestarts()
        CallAudio.onEngineStart = { [weak self] in self?.noteSleepDisturbed("the audio engine started again") }
    }

    /// Starts the `calls:get_live_call` subscription once the app's live sync is active (or as soon
    /// as a call begins), avoiding eager Convex WebSocket creation during cold launch.
    func startWatchingLiveCallsIfNeeded() {
        guard liveCallsTask == nil else { return }
        watchLiveCalls()
    }

    /// No call is ringing or running, though one may still show why it ended.
    var isIdle: Bool {
        run?.isFinished ?? true
    }

    // MARK: Running the state machine

    /// Starts a call: the session the screens show, the call's audio category, and its first timers.
    @discardableResult
    func begin(
        _ run: CallRun, effects: [CallEffect], isVideo: Bool, isCameraOn: Bool = false, ringsInApp: Bool = false
    ) -> CallRun {
        removeRun()
        startWatchingLiveCallsIfNeeded()
        audioRestore?.cancel()
        audioRestore = nil
        self.run = run
        center?.callToRejoin = nil
        watchPower(of: run)
        PaeoniaAudioSession.setCallActive(true)
        CallAudio.prepareCategory()
        center?.session = CallSession(
            id: run.callID,
            direction: run.machine.direction,
            phase: run.machine.phase,
            isVideo: isVideo,
            audioRoute: CallAudio.currentRoute(),
            camera: CallCameraChoice(isOn: isCameraOn),
            ringsInApp: ringsInApp
        )
        for effect in effects {
            perform(effect, for: run)
        }
        updateRingWatch(run)
        return run
    }

    func send(_ event: CallEvent, to run: CallRun) {
        guard run === self.run else { return }
        let previous = run.machine.phase
        let effects = run.machine.reduce(event, now: .now)
        // Before the effects, so an answer they send carries the version it was accepted at.
        run.media?.devicesVersion = run.machine.heldVersion ?? 0
        noteQuality(of: run, from: previous)
        publish(run, previous: previous)
        for effect in effects {
            perform(effect, for: run)
        }
        if case .reconnecting = previous, case .active = run.machine.phase {
            // Confirm recovery before the server expires the last pre-outage heartbeat.
            run.heartbeat?.cancel()
            run.heartbeat = nil
        }
        updateHeartbeat(run)
        updateRingWatch(run)
        if run.machine.phase != previous { followQuiet(in: run) }
    }

    private func publish(_ run: CallRun, previous: CallPhase) {
        guard let center, let current = center.session else { return }
        var session = current
        // The id changes when `start_call` joined the couple's live call instead.
        session.id = run.callID
        session.phase = run.machine.phase
        session.hasAudio = run.machine.hasAudio
        if session != current {
            center.session = session
        }
        reportProgress(of: run, from: previous)
        updatePictureInPicture()
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func perform(_ effect: CallEffect, for run: CallRun) {
        switch effect {
        case let .startTimer(timer, fireAt):
            run.timers[timer]?.cancel()
            run.timers[timer] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, fireAt.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                self?.send(.timerFired(timer), to: run)
            }
        case let .cancelTimer(timer):
            run.timers.removeValue(forKey: timer)?.cancel()
        case .prepareMedia, .connectMedia:
            connectMedia(run)
        case .restartConnection:
            run.media?.restart()
        case let .finish(reason, server, goodbye):
            finish(run, reason: reason, server: server, goodbye: goodbye)
        case let .ringback(isOn):
            CallAudio.logState(isOn ? "ringback on" : "ringback off")
            sounds.setRingback(isOn)
        case let .playConnected(haptic):
            playConnected(haptic: haptic)
        case let .askRingOutcome(ask):
            askRingOutcome(ask, of: run)
        }
    }

    private func makeMedia(
        for run: CallRun, servers: CallIceServers, initialTicket: WidgetLiveTicket?
    ) throws -> CallMediaSession {
        let session = center?.session
        let media = try CallMediaSession(
            callID: run.callID,
            devicesVersion: run.machine.heldVersion ?? 0,
            role: run.role,
            servers: servers,
            backend: backend,
            initialTicket: initialTicket,
            partnerCameraFeeds: partnerCameraFeeds.lanes,
            localCameraFeeds: localCameraFeeds.lanes,
            partnerScreenFeed: partnerScreen,
            isMuted: session?.isMuted ?? false,
            camera: session?.camera ?? CallCameraChoice(),
            heat: run.power?.state.heat ?? .normal,
            isLowPowerMode: run.power?.state.isLowPowerMode ?? false,
            camerasShown: camerasShown
        )
        media.onConnectionChange = { [weak self, weak run] isConnected in
            guard let self, let run else { return }
            // A late report from a call that already ended would turn the microphone on early in
            // the next one.
            if isConnected, run === self.run, !run.isFinished {
                CallAudio.noteMediaConnected()
            }
            if !isConnected {
                noteSleepDisturbed("the connection dropped")
            }
            send(isConnected ? .connected : .connectionLost, to: run)
        }
        media.onPartnerReturned = { [weak self, weak run] in if let self, let run { send(.partnerReturned, to: run) } }
        watchPartnerMute(of: media, in: run)
        watchConnection(of: media, in: run)
        watchScreens(of: media, in: run)
        watchPhotos(of: media, in: run)
        watchHearts(of: media, in: run)
        watchTogether(of: media, in: run)
        watchSleep(of: media, in: run)
        watchCameras(of: media, in: run)
        measureQuality(of: media, in: run)
        media.setScreenShapes(screenShapes)
        media.setFramingForPartner(framingForPartner)
        center?.session?.isTurned = CallHoldSensor.shared.heldSideways.of(.front)
        return media
    }

    /// Tells the server this phone is still in the call, while the call is answered.
    private func updateHeartbeat(_ run: CallRun) {
        guard run.heartbeat == nil, run.machine.phase.isAnswered else { return }
        let callID = run.callID
        run.heartbeat = Task { [backend] in
            while !Task.isCancelled {
                let beat = Task { try? await backend.heartbeat(callID: callID) }
                try? await Task.sleep(for: Self.heartbeatTimeout)
                beat.cancel()
                try? await Task.sleep(for: Self.heartbeatInterval - Self.heartbeatTimeout)
            }
        }
    }

    private func finish(_ run: CallRun, reason: CallEndReason, server: CallServerEnd?, goodbye: CallGoodbye?) {
        noteSleepEnd(of: run, reason: reason, server: server)
        run.stop()
        applyThermalTuning(.normal)
        sendQualityReport(of: run, reason: reason)
        sounds.stopAll()
        CallAudio.stopEngine()
        sayGoodbye(goodbye, in: run)
        finishedCallIDs.formUnion([run.callID, run.conversationID])
        pictureInPicture.setEnabled(false)
        if let server {
            let callID = run.callID
            run.serverEnd = Task { [backend] in
                switch server {
                case .decline:
                    try? await backend.declineCall(callID: callID)
                case .couldNotAnswer:
                    try? await backend.declineCall(callID: callID, couldNotAnswer: true)
                case .end:
                    try? await backend.endCall(callID: callID, deviceID: deviceID)
                case .endAsleep:
                    try? await backend.endCall(callID: callID, deviceID: deviceID, asleep: true)
                }
            }
        }
        if !run.isEndingFromSystem {
            afterGoodbye(in: run) { [system] in
                // iOS covers the app with its own "unavailable" sheet for an outgoing call it hears ended
                // before it connected, whatever the reason, so such a call ends as if the caller hung up.
                if run.machine.direction == .outgoing, !run.machine.didTalk {
                    Task { try? await system.requestEnd(run.conversationID) }
                } else {
                    system.reportEnded(run.conversationID, reason: reason)
                }
            }
        }
        scheduleClear(of: run)
        refreshCallContext()
        // Only a call the two of them talked on and hung up asks, not a declined or canceled ring. It asks one
        // question at most, the partner's card in Contacts first and then Siri.
        if reason == .hungUp, run.machine.didTalk, !PartnerContact.shared.offerAfterCall() {
            SiriCallPermission.askAfterCall()
        }
    }
}

// MARK: Media

private extension CallEngine {
    /// Starts the call's media session once, while the call rings or after the answer, and lets
    /// this phone answer the caller's offer once the call is answered. A start that fails while
    /// the call rings leaves the answer to try again. A start that fails after the answer ends
    /// the call.
    func connectMedia(_ run: CallRun) {
        if let media = run.media {
            if run.machine.phase.isAnswered {
                media.answer()
            }
        } else if run.mediaStart == nil {
            run.mediaStart = startMedia(run)
        }
    }

    func startMedia(_ run: CallRun) -> Task<Void, Never> {
        let isAnswered = run.machine.phase.isAnswered
        let callID = run.callID
        return Task {
            do {
                // Fetch TURN credentials and the relay ticket concurrently so the WebSocket opens
                // right away without paying a second serial Convex round-trip.
                async let serversTask = backend.iceServers(callID: callID)
                async let ticketTask: WidgetLiveTicket? = try? backend.liveTicket(callID: callID)
                let (servers, initialTicket) = (try await serversTask, await ticketTask)
                run.mediaStart = nil
                guard run === self.run, !run.isFinished else { return }
                let media = try makeMedia(for: run, servers: servers, initialTicket: initialTicket)
                run.media = media
                media.start()
                if run.machine.phase.isAnswered {
                    media.answer()
                }
            } catch {
                run.mediaStart = nil
                guard run === self.run, !run.isFinished else { return }
                if isAnswered {
                    send(.failed(CallFailure(error)), to: run)
                } else if run.machine.phase.isAnswered {
                    connectMedia(run)
                }
            }
        }
    }
}

extension CallEngine {
    /// Hangs up and waits, up to `leavingTimeout`, for the server to hear it while requests still
    /// carry the sign-in.
    func endForLeaving() async {
        latestLiveCall = nil
        center?.callToRejoin = nil
        guard let run, !run.isFinished else { return }
        send(.hangUp, to: run)
        guard let serverEnd = run.serverEnd else { return }
        let timeout = Task {
            try? await Task.sleep(for: Self.leavingTimeout)
            serverEnd.cancel()
        }
        await serverEnd.value
        timeout.cancel()
    }

    /// Hangs up while iOS closes the app. Nothing runs once `applicationWillTerminate` returns, so
    /// this keeps the main run loop going until the server has heard, which `endForLeaving`
    /// limits to `leavingTimeout`. Without it the partner's phone shows "Reconnecting" for a minute
    /// (`CallMachine.reconnectTimeout`) before the call ends.
    func endBeforeTermination() {
        guard let run, !run.isFinished else { return }
        var hasEnded = false
        Task {
            await endForLeaving()
            hasEnded = true
        }
        while !hasEnded {
            RunLoop.current.run(mode: .default, before: .now + 0.05)
        }
    }
}

private extension CallPhase {
    /// Someone answered, so the server's row is active and wants heartbeats.
    var isAnswered: Bool {
        switch self {
        case .connecting, .active, .reconnecting: true
        case .ringing, .ended: false
        }
    }
}

private extension CallEngine {
    /// Both phones' cameras, and the back camera's zoom and flashlight, which the call screen shows
    /// (`CallCenter.backCamera`).
    func watchCameras(of media: CallMediaSession, in run: CallRun) {
        watchCameraNotices(of: media, in: run)
        media.onPartnerCameras = { [weak self, weak run] sending in
            guard let self, let run else { return }
            partnerCamerasChanged(sending, in: run)
        }
        media.onHolds = { [weak self] isTurned, partnerIsTurned in
            guard let self else { return }
            center?.session?.isTurned = isTurned
            center?.session?.partnerIsTurned = partnerIsTurned
            // The main of the partner's two cameras is wide while their phone is on its side.
            updatePictureInPicture()
        }
        watchFraming(of: media, in: run)
        media.onBothCamerasTaken = { [weak self, weak run] in
            guard let self, let run else { return }
            bothCamerasTaken(in: run)
        }
        media.onCameraFailed = { [weak self, weak run] in
            guard let self, let run else { return }
            turnCamera(false, in: run)
            showCameraNotice(.couldNotStart, in: run)
        }
        media.onLocalCameras = { [weak self, weak run] cameras in
            guard let self, let run else { return }
            localCamerasChanged(cameras, in: run)
        }
        media.onBackCamera = { [weak self, weak run] backCamera in
            guard let self, let run, run === self.run else { return }
            center?.backCamera = backCamera
        }
        media.onBackCameraTorch = { [weak self, weak run] isOn in
            guard let self, let run, run === self.run, center?.backCamera?.isTorchOn != nil else { return }
            center?.backCamera?.isTorchOn = isOn
        }
    }
}
