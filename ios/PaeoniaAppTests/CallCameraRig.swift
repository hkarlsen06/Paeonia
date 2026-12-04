import Foundation
@testable import PaeoniaApp

/// The call's real cameras (`CallCameraMedia`, `CallCameras`, `CallCameraPolicy`) on a
/// `CallFakeCapture`, driven as `CallMediaSession` drives them, and checked at every moment against
/// what must hold whatever the timings. `violations` lists each break with its time.
@MainActor
final class CallCameraRig {
    let capture: CallFakeCapture
    let media: CallCameraMedia
    private(set) var plan = CallCameraPlan.off
    private(set) var violations: [String] = []

    private var choice = CallCameraChoice()
    private var conditions = CallCameraConditions(
        canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .large,
        shownHere: .large, partnerSendsBoth: false)
    private var shownHere = CallShownHere(isCameraOn: false, shown: .large)
    private var shrink: CallCaptureTimer?
    private var tries: CallPairTries
    private var lastFailureAt: Duration?
    /// Retries the cameras made on their own since the person last asked for both or the pair last sent.
    private var retries = 0
    /// Starts before the person's newest action, or the cameras' own newest failure or retry.
    private var startsBefore = CallByLane(repeating: 0)

    /// How long a camera may go without a frame (`CallCameras.firstFrameDeadline`).
    private static let deadline = CallCameras.firstFrameDeadline
    /// `CallCameraMedia.retryDelay`.
    private static let retryDelay: Duration = .seconds(3)

    init(phone: CallFakeCapture.Phone = .init(), seed: UInt64) {
        let capture = CallFakeCapture(phone: phone, seed: seed)
        self.capture = capture
        media = CallCameraMedia(
            factory: CallMediaFactory.shared, localFeeds: CallByLane { _ in CallVideoFeed() },
            partnerFeeds: CallByLane { _ in CallVideoFeed() }, hardware: { _ in capture })
        tries = media.pairTries
        media.onPairTriesChange = { [weak self] in self?.pairTriesChanged() }
        media.onAloneFailed = { [weak self] in self?.aloneFailed() }
        media.onSizeKept = { [weak self] in self?.sizeKept() }
        capture.afterEvent = { [weak self] in self?.checkNow() }
    }

    var now: Duration { capture.now }

    func wait(_ duration: Duration) {
        capture.advance(by: duration)
    }

    func wait(_ seconds: Double) {
        capture.advance(by: .milliseconds(Int(seconds * 1_000)))
    }

    // MARK: The person

    func turnOn(_ mode: CallCameraMode = .bothCameras) {
        act { setCamera(CallCameraChoice(isOn: true, mode: mode)) }
    }

    func turnOff() {
        act { setCamera(CallCameraChoice(isOn: false, mode: choice.mode)) }
    }

    func turnBackOn() {
        act { setCamera(CallCameraChoice(isOn: true, mode: choice.mode)) }
    }

    func flip() {
        act {
            var flipped = choice
            flipped.flip(plan.bothBlock)
            setCamera(flipped)
        }
    }

    func toggleFrontCamera() {
        act {
            var toggled = choice
            toggled.toggleFrontCamera(plan.bothBlock)
            setCamera(toggled)
        }
    }

    /// The app leaves the screen. Without Picture in Picture iOS stops the cameras.
    func leave(pictureInPicture: Bool) {
        act {
            if !pictureInPicture { capture.beginInterruption() }
            show(.small)
        }
    }

    func comeBack() {
        act {
            capture.endInterruption()
            show(.large)
        }
    }

    /// The partner's phone shows this phone's cameras at `size`, once a change to small has lasted.
    func partnerShows(_ size: CallShownSize) {
        act { change { $0.shownByPartner = size } }
    }

    func share(_ isSharing: Bool) {
        act { change { $0.isSharingScreen = isSharing } }
    }

    func heat(_ heat: CallHeat, lowPowerMode: Bool = false) {
        act {
            change {
                $0.heat = heat
                $0.isLowPowerMode = lowPowerMode
            }
        }
    }

    private func act(_ action: () -> Void) {
        startsBefore = capture.startCount
        action()
        checkNow()
    }

    // MARK: CallMediaSession's camera glue

    private func setCamera(_ choice: CallCameraChoice) {
        guard choice != self.choice else { return }
        if choice.isOn, choice.mode.isBoth, !(self.choice.isOn && self.choice.mode.isBoth) {
            media.askedForBoth()
            tries = media.pairTries
            retries = 0
        }
        self.choice = choice
        shownHere.cameraTurned(on: choice.isOn)
        apply()
        followShownHere()
    }

    private func show(_ size: CallShownSize) {
        if shownHere.show(size) {
            apply()
        }
        followShownHere()
    }

    private func change(_ body: (inout CallCameraConditions) -> Void) {
        body(&conditions)
        apply()
    }

    private func followShownHere() {
        guard shownHere.waitsToShrink else {
            shrink?.cancel()
            shrink = nil
            return
        }
        guard shrink == nil else { return }
        shrink = capture.after(CallShownHere.shrinkDelay) { [weak self] in
            guard let self else { return }
            shrink = nil
            if shownHere.shrink() {
                apply()
            }
        }
    }

    private func apply() {
        var conditions = conditions
        conditions.canRunBoth = media.pairTries.isSupported
        conditions.hasPairFailed = media.pairTries.hasFailed
        conditions.shownHere = shownHere.size
        plan = CallCameraPolicy.plan(choice, conditions)
        // Heat narrows a choice of both to the camera that runs, as the engine does for `CallMediaSession`.
        if choice.narrow(for: plan.bothBlock) {
            plan = CallCameraPolicy.plan(choice, conditions)
        }
        media.apply(plan)
    }

    // MARK: Invariants

    private func violate(_ what: String) {
        if !violations.contains(where: { $0.hasSuffix(what) }) {
            violations.append("\(Self.seconds(now)): \(what)")
        }
    }

    private static func seconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%.3f s", Double(seconds) + Double(attoseconds) / 1e18)
    }

    private func pairTriesChanged() {
        let old = tries
        let new = media.pairTries
        tries = new
        let phone = capture.phone
        if old.isSupported, !new.isSupported, phone.canRunBoth, phone.hasPairFormat {
            violate("the phone counts as unsupported though it has multi-camera and a pair format")
        }
        if !old.hasFailed, new.hasFailed {
            failed()
        } else if old.hasFailed, !new.hasFailed {
            retried()
        }
        apply()
    }

    /// Only a camera that failed its start, or sent no frame for the deadline while iOS let it run,
    /// fails the pair.
    private func failed() {
        lastFailureAt = now
        startsBefore = capture.startCount
        if !stoppedOverdue(.pair) {
            violate("the pair failed with no camera that failed or went the deadline without a frame")
        }
    }

    /// The engine turns the camera off (`CallMediaSession.onCameraFailed`), once a camera alone failed its
    /// start or sent no frame for the deadline while iOS let it run.
    private func aloneFailed() {
        if !stoppedOverdue(.alone) {
            violate("the camera alone failed with no failed start and no deadline without a frame")
        }
        setCamera(CallCameraChoice(isOn: false, mode: choice.mode))
    }

    /// A lone camera that failed a restart at a new size starts once more at its old size.
    private func sizeKept() {
        startsBefore = capture.startCount
        if !stoppedOverdue(.alone) {
            violate("a camera kept its size with no failed start and no deadline without a frame")
        }
    }

    private func stoppedOverdue(_ setup: CallCaptureSetup) -> Bool {
        capture.runs.contains { run in
            guard run.stoppedAt == now, run.capture.setup == setup else { return false }
            if run.failed { return true }
            guard run.sentAt == nil, let endedAt = run.endedAt else { return false }
            return capture.runningTime(from: endedAt, to: now) >= Self.deadline
        }
    }

    private func retried() {
        startsBefore = capture.startCount
        if let lastFailureAt, now - lastFailureAt < Self.retryDelay {
            violate("a retry came \(Self.seconds(now - lastFailureAt)) after the failure it retries")
        }
        retries += 1
        if retries > 1 {
            violate("the pair retried \(retries) times on its own without both cameras sending")
        }
    }

    private func checkNow() {
        if capture.pairSends {
            retries = 0
        }
        for lane in CallCameraLane.allCases {
            let starts = capture.startCount[lane] - startsBefore[lane]
            if starts > 1 {
                violate("one action started the \(lane) lane's camera \(starts) times")
            }
            if capture.hasDelivered(lane), let run = capture.current(lane), media.planned[lane] == run.capture.lens,
               media.lenses[lane] != run.capture.lens {
                violate("the \(lane) lane still shows its camera starting after its first frame")
            }
        }
    }

    /// After the person asked for both and nothing blocks them, both send.
    func expectBothSend() {
        guard plan.mode?.isBoth == true, capture.pairSends,
              CallCameraLane.allCases.allSatisfy({ media.lenses[$0] != nil })
        else {
            return violate("both cameras do not send, plan \(String(describing: plan.mode))")
        }
        expectPlannedRates()
    }

    /// A pair that can't run leaves the main camera sending alone until the person asks again.
    func expectMainAlone(_ lens: CallCameraLens) {
        guard plan.mode == .single(lens), media.lenses.firstLane(where: { $0 == lens }) != nil else {
            return violate("the \(lens) camera does not send alone, plan \(String(describing: plan.mode))")
        }
        expectPlannedRates()
    }

    /// A lone camera that can't start turns off, so neither phone waits for its first frame.
    func expectCameraOff() {
        guard plan.mode == nil, media.staged.states == CallByLane(repeating: .off) else {
            return violate("the camera neither sends nor turns off, it tells the partner \(media.staged.states)")
        }
    }

    /// Every camera that runs captures at its lens's planned frame rate.
    private func expectPlannedRates() {
        for lane in CallCameraLane.allCases {
            guard let lens = media.planned[lane], let rate = capture.frameRate(of: lane) else { continue }
            let expected = plan.limits[lens].maxFramesPerSecond
            if rate != expected {
                violate("the \(lane) lane's \(lens) camera runs at \(rate) fps, not the plan's \(expected)")
            }
        }
    }
}
