import Observation
import UIKit

/// What the call screens can ask the call engine to do. `CallEngine` is the real one. Developer
/// scenarios use one that does nothing and set `CallCenter.session` themselves.
@MainActor
protocol CallEngineActions: AnyObject {
    /// Starts a call to the partner, a video call with this person's camera on when `video` is
    /// true. `requestedHandle` is the name Recents or Siri asked to call, which must still be the
    /// partner's. The engine asks `isStillWanted` right before the call rings, after the microphone
    /// and camera questions, and starts nothing when it says no. The engine moves `session` through
    /// its phases and ends it with a failure it can name.
    func startCall(video: Bool, requestedHandle: String?, isStillWanted: @escaping @MainActor () -> Bool)
    /// Answers the partner's ringing call. This person's camera stays off unless `withVideo` is true.
    func answer(withVideo: Bool)
    func decline()
    func end()
    func setMuted(_ isMuted: Bool)
    /// Moves the sound between the earpiece and the speaker. With AirPods or a car connected,
    /// the call screen shows the system route picker instead.
    func toggleSpeaker()
    func setCameraOn(_ isOn: Bool)
    /// The flip button: from the front camera to both cameras, and from both or back alone to the front camera
    /// (`CallCameraChoice.flip`). Both run only while `CallCameraPolicy` lets them.
    func flipCamera()
    /// Turns the front camera off while showing the back camera, or back on alongside it
    /// (`CallCameraChoice.toggleFrontCamera`).
    func toggleFrontCamera()
    /// The shapes of this screen and of the strip it shows the partner's second picture in
    /// (`CallScreenShapes`), which the partner's cameras take. The call screen says them whenever its layout
    /// changes.
    func setScreenShapes(_ shapes: CallScreenShapes)
    func setPartnerFraming(_ framing: CallCameraFraming?, from surface: CallVideoSurface, in callID: UUID)
    /// With both cameras running, makes the small one the main one and the main one the small one.
    func swapCameras()
    /// Shows the system's screen sharing picker. Sharing starts once the person chooses there, and
    /// `CallSession.screenShare` says how the start goes. Nothing else can start a share.
    func startScreenShare()
    /// Ends this person's screen share, and the system's sharing indicator goes away.
    func stopScreenShare()
    /// Turns the partner's shared screen as their phone lies, or back (`CallSession.partnerScreenTurn`).
    func turnSharedScreen()
    /// Takes a photo of the call's videos as `layout` lays them out, drawn `scale` pixels to the point.
    /// `CallCenter.keepPhoto` saves it in a memory, and the partner's phone says that a photo was
    /// taken.
    func takePhoto(_ layout: CallPhotoLayout, scale: CGFloat)
    /// Sends the partner a heart while the call is under way, at most 3 a second, and says whether it
    /// went. Call hearts do not count toward the Us tab's hearts.
    @discardableResult func sendHeart() -> Bool
    /// How loudly the partner's voice plays right now, or nil while no sound has arrived.
    func partnerVoice() -> CallVoiceSample?
    /// Reads the partner's voice level without blocking `@MainActor` on WebRTC's threads.
    func readPartnerVoice() async -> CallVoiceSample?
    /// Tells the partner this person opened `together` while the call is under way. Something they
    /// just told the partner about, or that the partner just told them about, says nothing.
    func shareTogether(_ together: CallTogether)
    /// Turns sleep mode on or off for both phones while the call is under way. Turning it on stops
    /// each phone's screen share. A camera stays as its person left it and sends at sleep mode's
    /// limit (`CallVideoLimits.sleep`). On while the mode is on puts only this phone back to sleep.
    func setSleepMode(_ isOn: Bool)
    /// Shows the call again on this phone only, while sleep mode stays on for the partner.
    func wakeUpHere()
    /// Sets how long the sleeping call runs before it ends by itself, for both phones.
    func setSleepTimer(_ timer: CallSleepTimer)
    /// Hides `CallSession.cameraOffSuggestion` for the rest of the call. The same reason does not
    /// come back, though the other reason can.
    func dismissCameraOffSuggestion()
    /// Closes `CallSession.cameraNotice`.
    func dismissCameraNotice()
    /// Zooms the back camera. `factor` counts the way `CameraZoom` does.
    func setBackCameraZoom(_ factor: Double)
    /// Focuses the person's own camera where `point` lands on its video in a view of `size`.
    /// Returns false when the camera can't.
    @discardableResult func focusCamera(at point: CGPoint, in size: CGSize) -> Bool
    /// Turns the back camera's flashlight on or off. `CallCenter.backCamera` shows it once it does.
    func setBackCameraTorch(_ isOn: Bool)
    /// The partner's time zone for the night check, or nil when it is not known.
    func partnerTimeZone() async -> TimeZone?
    /// Keeps the partner and their time zone current for as long as a call screen shows them.
    /// Returns when the calling task is cancelled.
    func followCallContext() async
    /// Clears an ended call's screen now, as when the person swipes the no-answer screen down.
    func dismissEnded()
    /// Hangs up the call this person could rejoin (`CallCenter.callToRejoin`) without rejoining it, so the
    /// partner's phone stops waiting for this one.
    func endCallToRejoin()
    /// Keeps an ended call's screen until `dismissEnded()`, while the person records or sends
    /// from it.
    func holdEnded()
    /// True once the ended call `callID` holds no audio any more, so a recorder may start. False
    /// when the system has not let go of the call's audio in time, or a newer call holds it.
    func releaseAudio(of callID: UUID) async -> Bool
    /// A view that shows one side's video, its main camera while it has two. The engine keeps it current
    /// while the call runs, and it follows the main camera when that changes.
    func makeVideoView(_ source: CallVideoSource) -> UIView
    /// A view that shows one picture of the call screen's stage, always the same camera lane or screen.
    func makeVideoView(_ video: CallStageVideo) -> UIView
    /// Another view of the same frames of `video`, to blur around it, which Picture in Picture never takes as
    /// its source.
    func makeBackdropView(_ video: CallStageVideo) -> UIView
    /// A clear view to put behind the partner's photo, which Picture in Picture grows out of while
    /// the partner shows no video.
    func makePictureInPictureAnchor(partnerPhoto: UUID?, partnerName: String) -> UIView
    /// Where the partner is in the app and what they do there, which Picture in Picture shows.
    func setPictureInPicturePresence(_ presence: CallPictureInPicturePresence)
    /// How big this phone shows each camera. A camera captures and sends less while both phones
    /// show it small.
    func setCamerasShown(_ shown: CallCamerasShown)
}

extension CallEngineActions {
    func readPartnerVoice() -> CallVoiceSample? {
        partnerVoice()
    }
}

/// The live call for the whole app. The call screen, the bubble and the call buttons read it from
/// the environment. Only the engine changes `session`, `backCamera` and `partnerTimeZone`.
@MainActor
@Observable
final class CallCenter {
    var session: CallSession? {
        didSet {
            let usesProximitySensor = session?.usesProximitySensor ?? false
            if UIDevice.current.isProximityMonitoringEnabled != usesProximitySensor {
                UIDevice.current.isProximityMonitoringEnabled = usesProximitySensor
            }
            PaeoniaScreenAwake.set(session.map(Self.keepsScreenAwake) ?? false, for: .call)
            sessionDidChange?(oldValue, session)
        }
    }
    /// Hears each change to `session` as it happens, before any view draws it, so the call's
    /// overlay can decide in the same change whether the call shows full or small
    /// (`CallOverlayModel`).
    @ObservationIgnored var sessionDidChange: ((_ old: CallSession?, _ new: CallSession?) -> Void)?
    /// A call this person is in that the app runs no call for, such as after iOS closed the app
    /// during it. Only the engine sets it. A call button or the rejoin pill takes the call up here.
    var callToRejoin: CallToRejoin?
    /// Nil unless the back camera is on and sending. Kept out of `session`, because the call
    /// screen animates every change to it, and the zoom slider would then lag behind the finger.
    var backCamera: CallBackCamera?
    /// The partner's time zone from the engine's last read, nil when unknown or while their
    /// location sharing is off. The call screens show the partner's time from it, so the time is
    /// there in the screen's first frame and slides up with it.
    var partnerTimeZone: TimeZone?
    /// Saves a photo from the call, and its moving part when there is one, in a memory of the
    /// signed-in person's on the phone, the same memory for every photo of the call, and returns
    /// the memory's id, or nil when it did not save. The app sets it while someone is signed in.
    /// Without it a photo fails.
    @ObservationIgnored var keepPhoto: (@MainActor (Data, _ motion: PreparedVideo?, _ callID: UUID) async -> UUID?)?
    /// Runs when the person goes back to the app with Picture in Picture's own button, with what its
    /// window last said in words. The call overlay sets it to open that, or where the partner is.
    @ObservationIgnored var returnedFromPictureInPicture: (@MainActor (PresenceCallout?) -> Void)?
    /// Whether the partner's shared screen is on the display, so a screenshot shows it. The call overlay sets it.
    @ObservationIgnored var showsPartnerScreen: @MainActor () -> Bool = { true }
    @ObservationIgnored let engine: any CallEngineActions

    init(engine: any CallEngineActions, session: CallSession? = nil) {
        self.engine = engine
        self.session = session
    }

    /// True while the call overlay shows a call, the ready-to-call screen, or is still animating
    /// the call UI away after `session` cleared. `CallOverlayModel` updates it.
    var isOverlayShowingCall = false

    /// True while a call rings out, connects or runs, so a second call cannot start.
    var isInCall: Bool {
        guard let session else {
            return false
        }
        if case .ended = session.phase {
            return false
        }
        return true
    }

    /// True while a call runs, its ended screen lingers, the ready-to-call screen is up, or the
    /// call UI is still leaving. Moments that open by themselves wait until this is false, so they
    /// never play under the call UI.
    var isShowingCallUI: Bool {
        session != nil || isOverlayShowingCall
    }

    /// Video or a shared screen is watched without touching the phone, so it must not dim. A lit
    /// screen also keeps a camera sending, since iOS stops a locked phone's camera. The sleep screen
    /// keeps the screen awake itself, only while it shows (`CallSleepScreen`), so a bright app under the
    /// call's bubble still locks at night. A voice call leaves the screen to the proximity sensor and the
    /// idle timer.
    private static func keepsScreenAwake(_ session: CallSession) -> Bool {
        let showsPicture = session.camera.isOn || session.isPartnerCameraOn
            || session.isSharingScreen || session.isPartnerSharingScreen
        guard showsPicture, !session.sleep.isAsleepHere else {
            return false
        }
        return switch session.phase {
        case .ringing: session.direction == .outgoing
        case .connecting, .active, .reconnecting: true
        case .ended: false
        }
    }
}
