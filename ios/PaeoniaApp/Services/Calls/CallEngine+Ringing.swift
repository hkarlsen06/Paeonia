import AVFAudio
import Foundation
@preconcurrency import LiveCommunicationKit
import OSLog
import UIKit

/// Starting a call, and ringing for the partner's call from a VoIP push or the live query.
extension CallEngine {
    // MARK: Outgoing

    /// A call back stays with the person the app recognized before the busy and night questions.
    private func outgoingPartner(callBackPartnerID: UUID?, isStillWanted: @MainActor () -> Bool) async -> CallPartner? {
        guard isIdle else { return nil }
        let partner = await CallPartner.current()
        guard isIdle, isStillWanted() else { return nil }
        if let callBackPartnerID, partner?.userID != callBackPartnerID { return nil }
        if partner == nil { showEnded(.failed(.notPartner)) }
        return partner
    }

    /// The one way a call starts on this phone, for the call buttons and for start requests.
    /// A video call asks for the camera next to the microphone and starts with this person's camera
    /// on. Without the camera it goes out as a voice call. The questions come before the call
    /// shows, so a start that `isStillWanted` refuses once they are answered leaves nothing behind.
    func startOutgoing(
        callBackPartnerID: UUID?, coupleID: UUID?, video: Bool,
        isStillWanted: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard let partner = await outgoingPartner(callBackPartnerID: callBackPartnerID, isStillWanted: isStillWanted)
        else { return }
        let promptedForPermission = CallAudio.microphonePermission == .undetermined
            || (video && CallAudio.needsCameraPrompt)
        guard await CallAudio.microphoneAllowed() else {
            showEnded(.failed(.microphoneDenied))
            return
        }
        let isVideo = if video { await CallAudio.cameraAllowed() } else { false }
        // The partner may have changed while permission prompts were up, by a new nickname or a new
        // couple. Skip the second store read when permissions were already resolved without prompting.
        if promptedForPermission {
            guard isIdle, await CallPartner.current() == partner else { return }
        }
        guard isIdle, isStillWanted() else { return }
        startWatchingLiveCallsIfNeeded()
        let callID = UUID()
        let ringDeadline = Date.now + IncomingRing.defaultRingDuration + Self.ringGrace
        let (machine, effects) = CallMachine.outgoing(callID: callID, deviceID: deviceID, ringDeadline: ringDeadline)
        // The camera is on before the media starts, so the caller sees themselves while it rings.
        let run = begin(
            CallRun(machine: machine, conversationID: callID), effects: effects, isVideo: isVideo, isCameraOn: isVideo)
        run.isStillWanted = isStillWanted
        run.coupleID = coupleID
        if video, !isVideo {
            // A video call without the camera goes on as voice, and says why.
            showCameraNotice(.denied, in: run)
        }
        updateCameraOffSuggestion(in: run)
        CallStartRequests.log.notice("call starts: video=\(isVideo), call back=\(callBackPartnerID != nil)")
        do {
            // The system hands the request back to `handleStart`, which calls the server.
            try await system.startOutgoing(callID, to: partner.handle, isVideo: isVideo)
        } catch {
            send(.failed(.other), to: run)
        }
    }

    /// Reads the server's row every `ringWatchInterval` while the call rings, once the server has
    /// it, and while it connects or reconnects. The live query reports an answer, a cancel or a move at once,
    /// but its socket can stay on a network the phone left. After Wi-Fi turned off, a caller kept
    /// ringing for 18 seconds after the answer. Each read opens on the current network.
    func updateRingWatch(_ run: CallRun) {
        let isWatched = switch run.machine.phase {
        case .ringing: run.machine.isRegistered
        // A call that moved to another device leaves this one reconnecting, and its live query
        // may be stuck on a network the phone left.
        case .connecting, .reconnecting: true
        case .active, .ended: false
        }
        guard isWatched != (run.ringWatch != nil) else { return }
        guard isWatched else {
            run.ringWatch?.cancel()
            run.ringWatch = nil
            return
        }
        run.ringWatch = Task { [weak self, weak run, backend] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.ringWatchInterval)
                let row: LiveCall?
                do {
                    row = try await backend.liveCall()
                } catch {
                    continue
                }
                guard !Task.isCancelled, let self, let run, run === self.run else { return }
                // The rejoin offer after the run ends reads it.
                latestLiveCall = row
                follow(row, in: run)
            }
        }
    }

    func handleStart(_ request: CallSystemRequest) {
        guard let run, run.conversationID == request.conversationID, run.machine.phase == .ringing else {
            request.fail()
            return
        }
        // The system hands the start back a moment later, and a start request can be canceled
        // meanwhile, such as by going to the background. The server has not rung the partner yet.
        guard run.isStillWanted() else {
            request.fail()
            send(.hangUp, to: run)
            return
        }
        Task {
            guard await isForCurrentCouple(run) else { return request.fail() }
            do {
                let started = try await backend.startCall(
                    callID: run.callID, deviceID: deviceID, video: center?.session?.isVideo == true)
                guard run === self.run, !run.isFinished else {
                    request.fail()
                    // The person hung up while the server started the call, so stop a ring this
                    // phone started. A call it joined ends only when the person hung up here,
                    // because the partner is still in it, and can be rejoined.
                    if started.outcome == .ringing || run.machine.phase == .ended(.hungUp) {
                        finishedCallIDs.insert(started.callID)
                        try? await backend.endCall(callID: started.callID, deviceID: deviceID)
                    }
                    return
                }
                request.fulfill()
                send(.registered(started), to: run)
                // The live query can have named another device before `start_call` returned, while
                // the run still had its own id and passed the row over.
                if let latest = latestLiveCall, latest.callID == started.callID {
                    follow(latest, in: run)
                }
                reportCapabilities(of: run)
            } catch {
                request.fail()
                if CallBackend.isServerError(error) {
                    send(.failed(CallFailure(error)), to: run)
                } else {
                    // The answer may be lost after the server started the call, so the partner's
                    // phone may be ringing.
                    send(.startUnconfirmed(CallFailure(error)), to: run)
                }
            }
        }
    }

    /// Whether the call may ring. `start_call` rings whoever is the partner now, and names nobody. When the
    /// server names another couple than the one the call is for, the call goes away without a word. Without
    /// an answer nobody is called.
    private func isForCurrentCouple(_ run: CallRun) async -> Bool {
        guard let coupleID = run.coupleID else { return true }
        do {
            let current = try await currentCoupleID()
            guard run === self.run, !run.isFinished else { return false }
            if current == coupleID, run.isStillWanted() { return true }
            CallStartRequests.log.notice("call stopped before it rang: same couple=\(current == coupleID)")
            send(.ended(.hungUp), to: run)
            dismissEnded()
        } catch {
            send(.ended(.failed(CallFailure(error))), to: run)
        }
        return false
    }

    /// A start the system asks for by itself, with a call id of its own. No tap in Recents sent one
    /// on iOS 27, where a call back arrives as a user activity (`CallBack`). The system's call would
    /// ring at once, so it fails, and the same call goes through the start path as a call back,
    /// with the night question and every other check.
    func handleStartFromSystem(_ request: CallSystemRequest, handle: String?, isVideo: Bool) {
        request.fail()
        CallStartRequests.log.notice(
            "the system asked to start a call: video=\(isVideo), has handle=\(handle != nil), idle=\(self.isIdle)")
        guard isIdle else { return }
        center?.leaveCallBack(video: isVideo, handle: handle)
    }

    // MARK: Incoming

    /// Each push and how it rang, at `.notice` so a phone keeps the lines:
    /// `log show --predicate 'subsystem == "no.paeonia.app" AND category == "CallRing"'`.
    nonisolated static let ringLog = Logger(subsystem: "no.paeonia.app", category: "CallRing")

    /// PushKit checks that the call was reported when `completion` runs, not when its delegate
    /// method returns, so `completion` comes only after the report. `docs/features/calling.md`
    /// ("Ringing and connecting") says how that was checked.
    func receivePush(_ ring: IncomingRing?, mustReport: Bool, completion: @escaping @Sendable () -> Void) {
        let callID = ring?.callID.uuidString ?? "none"
        Self.ringLog.notice(
            "push: call=\(callID, privacy: .private), call push=\(ring != nil), must report=\(mustReport)")
        Task {
            if let ring {
                await reportIncoming(ring, mustReport: mustReport)
            } else if mustReport {
                // Not a call push, but iOS stops VoIP pushes to an app that reports no call.
                await reportEndedCall(UUID(), handle: CallPartner.handle(name: CallPartner.neutralName))
            }
            Self.ringLog.notice("push handled: call=\(callID, privacy: .private)")
            completion()
        }
    }

    /// Starts the `calls:get_live_call` subscription once the app's live sync is active (or as soon
    /// as a call begins), avoiding eager Convex WebSocket creation during cold launch.
    func startWatchingLiveCallsIfNeeded() {
        guard liveCallsTask == nil else { return }
        liveCallsTask = Task {
            while !Task.isCancelled {
                for await result in backend.liveCalls() {
                    if case let .value(call) = result {
                        await receiveLiveCall(call)
                    }
                }
                latestLiveCall = nil
                center?.callToRejoin = nil
                // The stream ends when the server refuses, such as without access. Try again later.
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private func receiveLiveCall(_ call: LiveCall?) async {
        latestLiveCall = call
        if let run, !run.isFinished {
            follow(call, in: run)
            return
        }
        offerRejoin(call)
        guard let call, call.state == .ringing, call.ringExpiresAt > .now,
              let partner = await CallPartner.current(), call.callerUserID == partner.userID
        else {
            return
        }
        let ring = IncomingRing(
            callID: call.callID,
            callerUserID: call.callerUserID,
            ringExpiresAt: call.ringExpiresAt,
            isVideo: call.isVideo
        )
        await reportIncoming(ring, mustReport: false)
    }

    /// Hands the server's row to the run. A start that joined the couple's live call learns here
    /// that the partner started it as a video call.
    private func follow(_ call: LiveCall?, in run: CallRun) {
        if let call, call.isVideo, call.callID == run.callID, run === self.run, center?.session?.isVideo == false {
            center?.session?.isVideo = true
            reportCapabilities(of: run)
        }
        send(.liveCall(call), to: run)
    }

    /// Offers the couple's running call when the app runs no call. A call that just ended here can
    /// still show as running for a moment, so it is offered only while it runs on another device.
    func offerRejoin(_ call: LiveCall?) {
        let rejoin = call.flatMap { call -> CallToRejoin? in
            let isHeldHere = call.callerDeviceID == deviceID || call.calleeDeviceID == deviceID
            guard call.state == .active, !(isHeldHere && finishedCallIDs.contains(call.callID)) else { return nil }
            return CallToRejoin(wasOnThisDevice: isHeldHere)
        }
        if center?.callToRejoin != rejoin {
            center?.callToRejoin = rejoin
        }
    }

    /// Rings for the partner's call, and reports it to the system before anything slow runs, even
    /// while Paeonia is open on screen, where the ring pill shows next to the system's banner. A
    /// call reported only at the answer let a starting iPadOS call UI find it answered and cover
    /// the app (`docs/features/calling.md`). A call that already rings is not reported again, because
    /// the system knows it, but the push's name still renames it, since the live query can ring
    /// before the push and has no name of its own. Such a push returns only once the first report
    /// lands: PushKit closes the app when a push completes before the system has its call, which
    /// a second push for one call to a closed app did. A call that already ended, or that arrives
    /// during another call, is reported and ended at once when iOS requires a report.
    func reportIncoming(_ ring: IncomingRing, mustReport: Bool) async {
        let callID = ring.callID.uuidString
        if let run, !run.isFinished, run.callID == ring.callID || run.conversationID == ring.callID {
            let report = run.systemReport
            Self.ringLog.notice(
                "already rings: call=\(callID, privacy: .private), waits for its report=\(report != nil)")
            await report?.value
            if ring.callerName != nil, run.machine.phase == .ringing {
                system.reportRenamed(run.conversationID, to: CallPartner.handle(for: ring))
            }
            return
        }
        guard isIdle, !reportedCallIDs.contains(ring.callID), !finishedCallIDs.contains(ring.callID),
              ring.ringExpiresAt > .now
        else {
            logNotRung(ring, mustReport: mustReport)
            if mustReport {
                await reportEndedCall(ring.callID, handle: CallPartner.handle(for: ring), isVideo: ring.isVideo)
            }
            return
        }
        reportedCallIDs.insert(ring.callID)
        let handle = CallPartner.handle(for: ring)
        let (machine, effects) = CallMachine.incoming(
            callID: ring.callID,
            deviceID: deviceID,
            ringDeadline: ring.ringExpiresAt + Self.ringGrace
        )
        let ringsInApp = UIApplication.shared.applicationState == .active
        let run = begin(
            CallRun(machine: machine, conversationID: ring.callID, callerUserID: ring.callerUserID),
            effects: effects,
            isVideo: ring.isVideo,
            ringsInApp: ringsInApp
        )
        Self.ringLog.notice(
            "rings: call=\(callID, privacy: .private), must report=\(mustReport), in app=\(ringsInApp)")
        let report = Task { await reportToSystem(run, from: handle, isVideo: ring.isVideo) }
        run.systemReport = report
        await report.value
    }

    private func logNotRung(_ ring: IncomingRing, mustReport: Bool) {
        let (idle, seen, ended) = (isIdle, reportedCallIDs.contains(ring.callID), finishedCallIDs.contains(ring.callID))
        Self.ringLog.notice(
            """
            not rung: call=\(ring.callID.uuidString, privacy: .private), idle=\(idle), seen=\(seen), \
            ended=\(ended), expired=\(ring.ringExpiresAt <= .now), must report=\(mustReport)
            """)
    }

    private func reportToSystem(_ run: CallRun, from handle: Handle, isVideo: Bool) async {
        do {
            try await system.reportIncoming(run.conversationID, from: handle, isVideo: isVideo)
            Self.ringLog.notice("the system rings: call=\(run.callID.uuidString, privacy: .private)")
            let (backend, callID, deviceID) = (backend, run.callID, deviceID)
            Task { await backend.ringReached(callID: callID, deviceID: deviceID) }
        } catch {
            // The system did not ring, such as under a Focus that silences calls.
            let (callID, reason) = (run.callID.uuidString, error.logDescription)
            Self.ringLog.error(
                "the system refused to ring: call=\(callID, privacy: .private), error=\(reason, privacy: .public)")
            send(.ended(.missed), to: run)
        }
    }

    /// Asks the server how a ring ended once its row is gone, so a ring this person declined on
    /// their other device does not end as a missed call, and a caller learns that no phone of the
    /// partner's could ring. A request that fails counts as missed or unanswered, and the machine
    /// stops waiting after `CallMachine.ringOutcomeTimeout`.
    func askRingOutcome(_ ask: Int, of run: CallRun) {
        let callID = run.callID
        Task { [weak self, weak run, backend] in
            let outcome = try? await backend.ringOutcome(callID: callID)
            guard let self, let run else { return }
            send(.ringOutcome(outcome, ask: ask), to: run)
        }
    }

    /// Reports a call and ends it at once, for a push iOS requires a report for.
    private func reportEndedCall(_ callID: UUID, handle: Handle, isVideo: Bool = false) async {
        reportedCallIDs.insert(callID)
        try? await system.reportIncoming(callID, from: handle, isVideo: isVideo)
        system.reportEnded(callID, reason: .missed)
    }

    func handleJoin(_ request: CallSystemRequest) {
        guard let run, run.conversationID == request.conversationID,
              run.machine.direction == .incoming, run.machine.phase == .ringing
        else {
            request.fail()
            return
        }
        // Protected data goes away about 10 seconds after a phone with a passcode locks, so a phone
        // locked just before the ring counts as unlocked.
        run.quality.noteAnswer(at: .now, onLockedPhone: !UIApplication.shared.isProtectedDataAvailable)
        // Answering from a closed app before the first unlock after a restart: the sign-in
        // cannot be read, so the server cannot be told.
        guard ClerkKeychainState.current() != .locked else {
            request.fail()
            send(.failed(.other), to: run)
            return
        }
        // iOS cannot ask for the microphone on a locked screen or in the background, so only a
        // refusal the person already gave stops the answer.
        let microphone = CallAudio.microphonePermission
        guard microphone != .denied else {
            request.fail()
            failForRefusedMicrophone(run)
            return
        }
        Task {
            do {
                let devicesVersion = try await backend.answerCall(callID: run.callID, deviceID: deviceID)
                guard run === self.run, run.machine.phase == .ringing else {
                    // The call ended here while the server took the answer, so end it there too.
                    request.fail()
                    try? await backend.endCall(callID: run.callID, deviceID: deviceID)
                    return
                }
                request.fulfill()
                // The ring is over. A ring that showed inside the app goes on as any other call.
                center?.session?.ringsInApp = false
                send(.answered(devicesVersion: devicesVersion), to: run)
                if microphone != .granted {
                    askForMicrophone(during: run)
                }
                if run.answersWithVideo { setCameraOn(true) }
            } catch {
                // A failed answer never joins the call.
                request.fail()
                let stoppedRinging = CallBackend.isServerError(error, code: CallBackend.notRingingCode)
                send(stoppedRinging ? .ended(.missed) : .failed(CallFailure(error)), to: run)
            }
        }
    }

    /// Ends a ring answered with the microphone already refused. Outside the app nothing else says why
    /// the call stopped, so a notification does. The open app's call screen says it with Open Settings.
    private func failForRefusedMicrophone(_ run: CallRun) {
        send(.failed(.microphoneDenied), to: run)
        if UIApplication.shared.applicationState != .active {
            Task { await CallMicrophoneNotice.post() }
        }
    }

    /// Asks for the microphone without holding up the call. iOS shows the question once the
    /// person opens the app, and until they answer the partner cannot hear them.
    private func askForMicrophone(during run: CallRun) {
        center?.session?.isWaitingForMicrophone = true
        Task {
            let isAllowed = await CallAudio.microphoneAllowed()
            guard run === self.run, !run.isFinished else { return }
            center?.session?.isWaitingForMicrophone = false
            if isAllowed {
                CallAudio.restartForMicrophone()
            } else {
                send(.failed(.microphoneDenied), to: run)
            }
        }
    }
}
