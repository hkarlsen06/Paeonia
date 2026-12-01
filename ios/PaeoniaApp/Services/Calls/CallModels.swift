import Foundation

/// The call with the partner, as the app shows it. `CallCenter.session` holds the live one.
/// `docs/calling-plan.md` has the rules.
nonisolated struct CallSession: Equatable, Identifiable, Sendable {
    /// The conversation UUID. The same id names the call in Convex, LiveCommunicationKit and the relay.
    /// It changes once, when `start_call` joins the couple's live call instead.
    var id: UUID
    let direction: CallDirection
    var phase: CallPhase
    /// The call started as a video call. It stays one whatever the cameras do later, so the
    /// system call UI and the call's row in "Just us" keep calling it video.
    var isVideo = false
    var isMuted = false
    var audioRoute: CallAudioRoute = .receiver
    /// What this person asked of their cameras.
    var camera = CallCameraChoice()
    /// What this phone's cameras do and send.
    var localCameras = CallLocalCameras()
    /// The width of each of this person's camera lanes over its height, as the phone is held. Nil
    /// until the lane's first frame. The viewfinder takes the main lane's shape, so it shows what
    /// the partner sees.
    var localAspectRatios = CallByLane<CGFloat?>(repeating: nil)
    /// The shape of the strip this screen shows the partner's second picture in, which the partner
    /// crops it to (`CallStripShape`).
    var stripShape = CallStripShape.fallback
    /// This phone and the partner's are held on their sides, so the phone that sends both cameras sends its
    /// main picture wide (`CallCameraCrop.main`). The partner's is as it says (`CallSignal.Message.hold`),
    /// and upright until it has.
    var isTurned = false
    var partnerIsTurned = false
    /// Whether the frames of each of this person's camera lanes and each of the partner's that show are
    /// cut to a shape the sender chose, as of the frame shown (`CallCropFollow`), which a view fills or
    /// shows whole by. The partner's `partnerCameras.isCropped` and the plan say what comes next.
    var shownCrops = CallShownCrops()
    /// The partner's cameras as their phone reports them.
    var partnerCameras = CallCameraSending.off
    /// How many `camera` messages of the partner's this phone has heard, so the stage can say which it has
    /// drawn (`CallEngineActions.partnerCamerasDrawn`).
    var partnerCamerasHeard = 0
    /// This person's two cameras as the stage draws them while they give way to the partner's (`CallTurns`).
    /// Capture gives way at once, and the stage keeps drawing the pair until the partner's `camera` message
    /// says they send both, so both tiles turn in one motion, or until `CallEngine.ownPairWait` is over.
    var ownPairGivingWay: CallLocalCameras?
    /// The partner's lane the screens show. It follows their main lane once a frame of it shows
    /// here (`CallCameraFeeds`), so a switch shows no black and no frame from before.
    var partnerMainLane = CallCameraLane.first
    var partnerPictures = CallByLane(repeating: CallPicture())
    /// This person's screen share (`CallScreenCapture`).
    var screenShare = CallScreenShare.off
    var isPartnerSharingScreen = false
    /// The width of the partner's shared screen over its height. Nil until its first frame arrives.
    var partnerScreenAspectRatio: CGFloat?
    /// The partner shares their screen, but no new frame has arrived for a moment, so the last one
    /// would stand still. The screens show it blurred instead. The partner's phone sends the last
    /// frame again every second while their screen stays still, so a still screen never counts.
    var isPartnerScreenStalled = false
    /// Set while the call's connection is weak, and says whose end is weak. Nil while it is fine.
    var weakConnection: CallWeakSide?
    /// Why the call screen offers to turn this person's camera off, or nil when it does not.
    var cameraOffSuggestion: CallCameraOffSuggestion?
    /// What the call says about a photo of the call for a few seconds.
    var photoNotice: CallPhotoNotice?
    /// Goes up by one each time either person takes a photo, or the partner a screenshot of this
    /// person's shared screen, so the call screens flash and tap once for each.
    var photoFlashes = 0
    /// Goes up by one for each heart either person sends, so the heart over the partner's face or
    /// video pulses once for each.
    var heartPulses = 0
    /// Goes up by one for each heart from the partner, so VoiceOver says it.
    var partnerHearts = 0
    /// What the partner last opened from Together during the call, which their callout says.
    var partnerTogether: CallTogetherNews?
    /// Sleep mode, which either partner turns on for both, and whether each seems to sleep.
    var sleep = CallSleep()
    /// What the call says for a few seconds after the partner turned sleep mode on or off.
    var sleepNotice: CallSleepNotice?
    /// The call was answered before the person said whether Paeonia may use the microphone, so
    /// the partner cannot hear them until they open the app and allow it.
    var isWaitingForMicrophone = false
    /// The partner's call rings inside the app too, as the ring pill or the full call screen,
    /// because Paeonia was open on screen when it came in. The system rings for it as well. It stays
    /// set when that ring ends unanswered, so the ring says why where it rang. Answering clears it.
    var ringsInApp = false

    /// This person's screen sends to the partner.
    var isSharingScreen: Bool {
        screenShare == .on
    }

    /// The call has finished and only its ended line stays for a moment.
    var isEnded: Bool {
        if case .ended = phase { true } else { false }
    }

    /// This person's call rang out with no answer, so its ended screen stays and offers to call
    /// again or leave a voice message or a video.
    var offersFollowUp: Bool {
        direction == .outgoing && (phase == .ended(.noAnswer) || phase == .ended(.couldNotRing))
    }

    /// The partner's video has a window: a camera of theirs sends, or iOS paused it for a moment.
    var isPartnerCameraOn: Bool {
        partnerCameras.isOn
    }

    var partnerMainCamera: CallCameraState {
        partnerCameras.states[partnerMainLane]
    }

    var partnerMainPicture: CallPicture {
        partnerPictures[partnerMainLane]
    }

    /// The shape of this person's main camera lane, which their viewfinder shows.
    var localMainAspectRatio: CGFloat? {
        localAspectRatios[localCameras.sending.main]
    }

    /// A voice call on the phone's own earpiece or speaker, which the person may hold to their ear.
    /// The screen turns off there, so their cheek cannot press anything, and `CallEngine` moves the
    /// speaker's sound to the earpiece. An incoming ring is not held to the ear.
    var usesProximitySensor: Bool {
        let isOnPhone = audioRoute == .receiver || audioRoute == .speaker
        guard isOnPhone, !camera.isOn, !isPartnerCameraOn, !isSharingScreen, !isPartnerSharingScreen
        else { return false }
        return switch phase {
        case .ringing: direction == .outgoing
        case .connecting, .active, .reconnecting: true
        case .ended: false
        }
    }
}

/// This person's screen share. The system's picker can close without telling the app, so the time
/// the picker is up counts as `off`.
nonisolated enum CallScreenShare: Equatable, Sendable {
    case off
    /// The person picked in the system's picker, and the stream is starting.
    case starting
    case on
    /// The picker could not show, or the stream did not start. The call says so for a few seconds,
    /// then it is `off` again.
    case failed
}

nonisolated enum CallPhotoNotice: Equatable, Sendable {
    /// This person took a photo, which was saved in the memory `memoryID`. `thumbnail` is a small
    /// JPEG for the notice. `id` is new for each photo, so each one shows as a new notice.
    case taken(id: UUID, thumbnail: Data, memoryID: UUID)
    case partnerCaptured(CallCapture)
    /// The frame could not be read or saved.
    case failed
}

/// What the partner caught of this person: a photo of their video, or a screenshot while their shared
/// screen showed on the partner's phone. The raw value is the call message's type (`CallSignal`).
nonisolated enum CallCapture: String, Equatable, Sendable {
    case photo
    case screenshot
}

/// Something to do together that a person opened during a call: today's question, a topic, a
/// question of a live topic round, or a memory. The partner's call says so, and a tap opens the same
/// thing. Games and the drawing tell the partner through presence instead.
nonisolated enum CallTogether: Equatable, Sendable {
    case question
    case topic(key: String)
    /// The question both partners answer in a live round of a topic. An open round on the partner's
    /// phone moves to it.
    case round(TopicRound)
    case memory(id: UUID)

    /// Longer than any topic key the catalog has. A longer one from the relay is refused.
    static let maxTopicKeyLength = 64
}

/// One `CallTogether` from the partner. `id` is new for each, so opening the same thing again says
/// it again.
nonisolated struct CallTogetherNews: Equatable, Sendable {
    let id: UUID
    let together: CallTogether
}

/// What the call screen can change about the back camera while it sends. Nil when the camera
/// can't do that.
nonisolated struct CallBackCamera: Equatable, Sendable {
    var zoom: CameraZoom?
    var isTorchOn: Bool?
}

nonisolated enum CallDirection: Equatable, Sendable {
    case outgoing
    case incoming
}

nonisolated enum CallPhase: Equatable, Sendable {
    /// An outgoing call waits for the partner. An incoming one rings on the system call UI, or
    /// inside the app while it is open (`CallSession.ringsInApp`).
    case ringing
    /// Answered, and the phones are connecting.
    case connecting
    /// Talking since `since`, which the call timer counts from.
    case active(since: Date)
    /// The connection dropped and the phones are trying again. `since` is when the call started,
    /// so the timer keeps counting.
    case reconnecting(since: Date)
    /// The call is over. The call screen shows why for a moment, then `CallCenter` clears the session.
    case ended(CallEndReason)
}

nonisolated enum CallEndReason: Equatable, Sendable {
    /// Someone ended a call that was going.
    case hungUp
    /// The partner did not answer, declined, or the ring ran out.
    case noAnswer
    /// No phone of the partner's could ring: the server woke none and Paeonia was not open on any.
    case couldNotRing
    /// You did not answer an incoming call before it stopped ringing.
    case missed
    /// Another of your devices answered.
    case answeredElsewhere
    /// You declined on another of your devices, so nothing was missed.
    case declinedElsewhere
    /// You started the call again on another of your devices, so it goes on there.
    case movedElsewhere
    case failed(CallFailure)
}

/// A running call of this person's that the app runs no call for (`CallCenter.callToRejoin`).
nonisolated struct CallToRejoin: Equatable, Sendable {
    /// The server still has the person in the call on this device, so the app closed during it
    /// and the partner's phone waits for it. Otherwise the call runs on another of their devices.
    let wasOnThisDevice: Bool
}

nonisolated enum CallFailure: Equatable, Sendable {
    /// The phone has no connection (`PaeoniaFailure.offline`).
    case offline
    /// The phones could not reach each other, or the connection did not come back.
    case couldNotConnect
    /// Paeonia may not use the microphone.
    case microphoneDenied
    /// A call back from Recents or Siri to someone who is no longer the partner.
    case notPartner
    /// Any other error. The copy says something went wrong and to try again.
    case other
}

nonisolated enum CallAudioRoute: Equatable, Sendable {
    case receiver
    case speaker
    /// AirPods, a headset or a car. `name` is the route's name from the system.
    case external(name: String)
}

nonisolated enum CallVideoSource: Equatable, Sendable {
    case local
    case partner
    /// The partner's shared screen.
    case partnerScreen
}

/// One of the partner's camera lanes, as their phone reports it over the relay.
nonisolated enum CallCameraState: Equatable, Sendable {
    case off
    case on
    /// The camera is on, but iOS stopped it for now, such as when the partner left the app without
    /// Picture in Picture or another app took the camera. It sends again by itself.
    case paused
}

/// What one of the partner's camera lanes shows here.
nonisolated struct CallPicture: Equatable, Sendable {
    /// The width of the lane's video over its height, as their phone is held. Nil until the first
    /// frame arrives. The bubble takes this shape, so it shows the whole picture.
    var aspectRatio: CGFloat?
    /// The lane sends, but no new frame has arrived for a moment, so the last one would stand
    /// still. The screens show it blurred instead.
    var isStalled = false
    /// A frame of the lane's current run has shown here, since the lane last went off. A frame the
    /// stage keeps while it closes the lane's picture belongs to the run before.
    var showsRun = false
    /// The lane turned on with no frame of its run, and its first one has not come. On a phone it comes 0.5
    /// to 2.3 s after the `camera` message, so the stage covers the picture until then, as it covers this
    /// person's own camera while it starts.
    var isStarting = false
}

nonisolated extension CallSession {
    /// The partner's `camera` message, which the stage turns to at once (`CallStageSpin`), so the turn
    /// answers their flip. A lane that turns on before a frame of its run has shown starts, until
    /// `partnerFrameShown`. A frame can come before the message, and then the lane shows it from the start.
    /// A pair that gives way to the partner's (`ownPairGivingWay`) goes with this message.
    mutating func hearPartnerCameras(_ sending: CallCameraSending) {
        for lane in CallCameraLane.allCases {
            if sending.states[lane] == .off { partnerPictures[lane].showsRun = false }
            let isOn = sending.states[lane] == .on
            let wasStarting = partnerPictures[lane].isStarting || partnerCameras.states[lane] == .off
            partnerPictures[lane].isStarting = isOn && wasStarting && !partnerPictures[lane].showsRun
        }
        partnerCameras = sending
        partnerCamerasHeard += 1
        if sending.sendsBoth { ownPairGivingWay = nil }
    }

    /// The first frame of the partner's `lane` since it last went off shows here.
    mutating func partnerFrameShown(on lane: CallCameraLane) {
        partnerPictures[lane].showsRun = true
        partnerPictures[lane].isStarting = false
    }

    /// The partner's cameras without a lane that is still starting, as Picture in Picture shows them, so
    /// a picture there opens only once it has something to show.
    var partnerCamerasShowingFrames: CallCameraSending {
        var cameras = partnerCameras
        for lane in CallCameraLane.allCases where partnerPictures[lane].isStarting {
            cameras.states[lane] = .off
        }
        if cameras.states[cameras.main] == .off, cameras.states[cameras.main.other] != .off {
            cameras.main = cameras.main.other
        }
        return cameras
    }
}

/// Whose end of the call has the weak connection.
nonisolated enum CallWeakSide: Equatable, Sendable {
    case mine
    case partners
}

/// Why the call screen offers to turn this person's camera off.
nonisolated enum CallCameraOffSuggestion: Equatable, Sendable {
    /// The battery is low and the phone is not charging.
    case lowBattery
    /// The phone is hot, and iOS will slow it down.
    case hot
}

nonisolated struct CallShownCrops: Equatable, Sendable {
    var local = CallByLane(repeating: false)
    var partner = CallByLane(repeating: false)
}
