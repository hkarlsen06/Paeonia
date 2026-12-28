import Foundation

/// The call with the partner, as the app shows it. `CallCenter.session` holds the live one.
/// `docs/features/calling.md` has the rules.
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
    /// The partner's phone said they muted their microphone (`CallSignal.Message.muted`).
    var isPartnerMuted = false
    var audioRoute: CallAudioRoute = .receiver
    /// What this person asked of their cameras.
    var camera = CallCameraChoice()
    /// What this phone's cameras do and send.
    var localCameras = CallLocalCameras()
    /// The width of each of this person's camera lanes over its height, as the phone is held. Nil
    /// until the lane's first frame.
    var localAspectRatios = CallByLane<CGFloat?>(repeating: nil)
    var viewfinderFraming: CallCameraFraming?
    /// The shape of the strip this screen shows the partner's second picture in, which the partner's
    /// own screen shows it in too (`CallStripShape`).
    var stripShape = CallStripShape.fallback
    /// This phone and the partner's are held on their sides, so the phone that sends both cameras sends its
    /// main picture wide (`CallCameraCrop.main`). The partner's is as it says (`CallSignal.Message.hold`),
    /// and upright until it has.
    var isTurned = false
    var partnerIsTurned = false
    /// The partner's cameras as their phone reports them.
    var partnerCameras = CallCameraSending.off
    /// This person's two cameras as the stage draws them while they give way to the partner's (`CallTurns`).
    /// Capture gives way at once, and the stage keeps drawing the pair until the partner's `camera` message
    /// says they send both, so both pairs slide in one motion, or until `CallEngine.ownPairWait` is over.
    var ownPairGivingWay: CallLocalCameras?
    /// The partner's lane the screens show. It follows their main lane once a frame of it shows
    /// here (`CallCameraFeeds`), so a switch shows no black and no frame from before.
    var partnerMainLane = CallCameraLane.first
    var partnerPictures = CallByLane(repeating: CallPicture())
    /// This person's screen share (`CallScreenCapture`).
    var screenShare = CallScreenShare.off
    /// What the call says for a few seconds about a share that did not start or ended by itself.
    var shareNotice: CallShareNotice?
    var isPartnerSharingScreen = false
    /// The width of the partner's shared screen over its height, as this phone turns it. Nil until its first frame
    /// arrives.
    var partnerScreenAspectRatio: CGFloat?
    /// How the partner's phone lies from the screen it shares, and whether this person turned the share to match.
    var partnerScreenTurn = CallSharedScreenTurn()
    /// The partner shares their screen, but no new frame has arrived for a moment, so the last one
    /// would stand still. The screens show it blurred instead. The partner's phone sends the last
    /// frame again every second while their screen stays still, so a still screen never counts.
    var isPartnerScreenStalled = false
    /// Set while the call's connection is weak, and says whose end is weak. Nil while it is fine.
    var weakConnection: CallWeakSide?
    /// Set while this phone's cameras and screen send nothing for a weak connection (`CallUplink`), and says whose:
    /// this phone's upload, or either phone's while the partner's upload is weak too. Nil while video sends.
    var videoPausedFor: CallWeakSide?
    /// Why the call screen offers to turn this person's camera off, or nil when it does not.
    var cameraOffSuggestion: CallCameraOffSuggestion?
    /// What the call says about this person's camera, or nil (`CallCameraNotice`).
    var cameraNotice: CallCameraNotice?
    /// This person paused their location, but the relay didn't answer, so the partner's phone still has their
    /// address. The call says so once, until they close it (`CallEngine+Address.swift`).
    var stillShowsAddress = false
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
    /// The quiet screen, which each person has on their own phone alone.
    var quiet = CallQuietMode()
    /// The system has given this call the phone's sound. It takes it back for another call or an alarm, and then
    /// nobody hears this person, whatever their microphone says. Only the quiet screen goes by it.
    var hasAudio = true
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
        guard direction == .outgoing, case let .ended(reason) = phase else { return false }
        return switch reason {
        case .noAnswer, .couldNotRing, .partnerCouldNotAnswer: true
        default: false
        }
    }

    /// The ended screen says something the person needs time to read or act on, such as Open Settings
    /// or Call again, so it stays until they swipe it away, or for `CallEngine.noAnswerLinger`, and
    /// opens full when the call was small.
    var holdsEndedScreen: Bool {
        guard case let .ended(reason) = phase else { return false }
        if case .failed = reason { return true }
        return offersFollowUp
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

    /// A call the person may hold to their ear. The screen turns off there, so their cheek cannot press
    /// anything, and `CallEngine` moves the speaker's sound to the earpiece. A call on the earpiece keeps
    /// the sensor whatever video starts, because a phone held to the ear is always on the earpiece, and the
    /// screen would light against the cheek. A speaker call drops it for video, and in sleep mode, where a
    /// phone laid face down would move the partner's breathing to the earpiece. An incoming ring is not held
    /// to the ear.
    var usesProximitySensor: Bool {
        let isHeld = switch phase {
        case .ringing: direction == .outgoing
        case .connecting, .active, .reconnecting: true
        case .ended: false
        }
        guard isHeld else { return false }
        return switch audioRoute {
        case .receiver: true
        case .speaker:
            !sleep.isAsleepHere && !camera.isOn && !isPartnerCameraOn && !isSharingScreen && !isPartnerSharingScreen
        case .external: false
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
    /// The couple's drawing. It goes over the call too, because presence says nothing while either
    /// partner hides it.
    case drawing
    /// The Games tab, for the same reason.
    case games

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

    /// Answered and not over: the two talk, or their phones are finding each other again.
    var isUnderWay: Bool {
        switch self {
        case .active, .reconnecting: true
        default: false
        }
    }
}

nonisolated enum CallEndReason: Equatable, Sendable {
    /// Someone ended a call that was going.
    case hungUp
    /// The partner did not answer, declined, or the ring ran out.
    case noAnswer
    /// No phone of the partner's could ring: the server woke none and Paeonia was not open on any.
    case couldNotRing
    /// The partner's phone rang but could not take the call, such as with the microphone refused.
    case partnerCouldNotAnswer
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
    /// A start, such as a call back from Recents or Siri, with no partner to call.
    case notPartner
    /// The server refused another call so soon after many others.
    case tooManyCalls
    /// The person paused location sharing, so the call must go through the relay, and the relay
    /// is out.
    case relayUnavailable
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

/// One of a phone's camera lanes, as the partner hears it over the relay.
nonisolated enum CallCameraState: Equatable, Sendable {
    case off
    /// The phone's person asked for the camera and it has sent no frame yet, which takes a phone 0.5 to
    /// 2.3 s. Both stages show its picture under a cover from the ask (`CallLocalCameras.staged`).
    case starting
    case on
    /// The camera is on, but iOS stopped it for now, such as when the partner left the app without
    /// Picture in Picture or another app took the camera. It sends again by itself.
    case paused
}

/// What one of the partner's camera lanes shows here.
nonisolated struct CallPicture: Equatable, Sendable {
    /// The width of the lane's video over its height, as their phone is held. Nil until the first
    /// frame arrives.
    var aspectRatio: CGFloat?
    /// The lane sends, but no new frame has arrived for a moment, so the last one would stand
    /// still. The screens show it blurred instead.
    var isStalled = false
    /// The lane started, or turned on with no frame of its run, and its first frame has not come here. The
    /// stage covers the picture until then, as it covers this person's own camera while it starts.
    var isStarting = false
}

nonisolated extension CallSession {
    /// The partner's `camera` message, which the stage slides to at once (`CallTileSlide`), so the slide
    /// answers their flip from their tap. A lane that starts, or turns on from off, starts here until the
    /// first frame of its run shows (`partnerFrameShown`), which can come before the message that says it
    /// sends. A frame that comes while the lane is off is no frame of its run. A pair that gives way to the
    /// partner's (`ownPairGivingWay`) goes with this message.
    mutating func hearPartnerCameras(_ sending: CallCameraSending) {
        for lane in CallCameraLane.allCases {
            let was = partnerCameras.states[lane]
            partnerPictures[lane].isStarting = switch sending.states[lane] {
            case .off, .paused: false
            case .starting: was != .starting || partnerPictures[lane].isStarting
            case .on: was == .off || partnerPictures[lane].isStarting
            }
        }
        partnerCameras = sending
        if sending.sendsBoth { ownPairGivingWay = nil }
    }

    /// This person's cameras as the stage draws them, with a pair that gives way still drawn
    /// (`CallStageCameras.ownShown`), so the call screen's pill and photo agree with the stage.
    var shownLocalCameras: CallCameraSending {
        CallStageCameras.shown((ownPairGivingWay ?? localCameras).staged, beside: partnerCameras)
    }

    /// The first frame of the partner's `lane` since it last went off shows here.
    mutating func partnerFrameShown(on lane: CallCameraLane) {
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

/// Why the call screen offers a thermal or battery camera action, or hints about active effects.
nonisolated enum CallCameraOffSuggestion: Equatable, Sendable {
    /// The battery is low and the phone is not charging.
    case lowBattery
    /// The phone is getting warm (`serious`) while both cameras run, recommending turning off the front camera.
    case warmDualCamera
    /// The phone is warm or hot while system camera effects (Portrait, Center Stage or Studio Light) are active.
    case cameraEffects
    /// The phone is hot (`critical`), and iOS will slow it down.
    case hot
}

/// Why this person's camera, or its flashlight, didn't do what they asked, which the call says beside its video.
nonisolated enum CallCameraNotice: Equatable, Sendable {
    /// The camera isn't allowed, so it stays off, also for a video call or an answer with video, which go on as
    /// voice. It stays until the person closes it or the camera turns on, and offers Settings.
    case denied
    /// The camera didn't start, or sent nothing in time, so it turned off. It stays until the person closes it or
    /// tries again.
    case couldNotStart
    /// Both cameras narrowed to the one that runs, because the phone is warm or in Low Power Mode, which last.
    case oneCamera(isLowPowerMode: Bool)
    case flashlightUnavailable

    /// The notice goes by itself after a moment, because it asks nothing of the person.
    var passes: Bool {
        switch self {
        case .denied, .couldNotStart: false
        case .oneCamera, .flashlightUnavailable: true
        }
    }
}
