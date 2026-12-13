import SwiftUI

/// Blurs a paused camera's last frame under a pause symbol and says so, or shows the symbol alone where the
/// words don't fit, such as in a small preview or at a large text size.
struct CallPausedCameraCover: View {
    let text: Text

    var body: some View {
        // The material blurs the video under it, which is a UIKit view that a SwiftUI blur can't reach.
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: PaeoniaSpacing.space8) {
                        symbol
                        text
                            .font(PaeoniaTypography.caption)
                            .multilineTextAlignment(.center)
                    }
                    .padding(PaeoniaSpacing.space8)
                    symbol
                }
                .foregroundStyle(.white)
            }
            .transition(.opacity)
    }

    private var symbol: some View {
        Image(systemName: "pause.fill")
            .font(.system(size: 22, weight: .semibold))
            .accessibilityHidden(true)
    }
}

/// Covers a camera while it starts, this person's own or the partner's, which takes a phone 0.5 to 2.3 s, so
/// its picture never shows black or an old frame, and its first frame fades in. The cover comes at once,
/// because a picture that opens as it fades in would show black through it.
struct CallStartingCameraCover: View {
    let isStarting: Bool

    private static let fill = Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartner, by: 0.2)

    var body: some View {
        ZStack {
            if isStarting {
                Rectangle()
                    .fill(Self.fill)
                    .overlay { ProgressView().tint(.white) }
                    .transition(.opacity)
            }
        }
        .animation(isStarting ? nil : PaeoniaMotion.stateChange, value: isStarting)
    }
}

/// Covers the partner's last frame while their video has stopped, so it never stands still as if
/// they had frozen. A paused camera says so, and a stall shows a spinner until frames come again.
struct CallPartnerVideoCover: View {
    let session: CallSession
    /// The camera lane it covers. Nil is the main one, which the small windows show.
    var lane: CallCameraLane?
    let partnerName: String

    private var camera: CallCameraState {
        session.partnerCameras.states[lane ?? session.partnerCameras.main]
    }

    private var picture: CallPicture {
        session.partnerPictures[lane ?? session.partnerCameras.main]
    }

    var body: some View {
        ZStack {
            if camera == .paused {
                CallPausedCameraCover(text: Text(.callsPartnerCameraPaused(partnerName)))
            } else if picture.isStalled, camera == .on {
                cover { ProgressView().tint(.white) }
            }
        }
        .animation(PaeoniaMotion.stateChange, value: camera)
        .animation(PaeoniaMotion.stateChange, value: picture.isStalled)
    }

    /// What VoiceOver says about the partner's video while it has stopped.
    static func accessibilityValue(of session: CallSession, lane: CallCameraLane? = nil, partnerName: String) -> Text {
        let lane = lane ?? session.partnerCameras.main
        if session.partnerCameras.states[lane] == .paused { return Text(.callsPartnerCameraPaused(partnerName)) }
        if session.partnerPictures[lane].isStalled { return Text(.callsPartnerVideoStalled(partnerName)) }
        return Text(verbatim: "")
    }

    /// The material blurs the video under it, which is a UIKit view that a SwiftUI blur can't reach.
    private func cover(@ViewBuilder _ content: () -> some View) -> some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay { content() }
            .transition(.opacity)
    }
}

/// Covers the partner's shared screen with a spinner until its first picture arrives, because it
/// shows as soon as the partner starts, and blurs its last picture while new ones are late, so it
/// never stands still as if their screen had frozen.
struct CallPartnerScreenCover: View {
    let session: CallSession

    /// No picture has come yet, or none has come for a moment.
    static func isWaiting(_ session: CallSession) -> Bool {
        session.partnerScreenAspectRatio == nil || session.isPartnerScreenStalled
    }

    static func accessibilityValue(of session: CallSession, partnerName: String) -> Text {
        isWaiting(session) ? Text(.callsPartnerScreenWaiting(partnerName)) : Text(verbatim: "")
    }

    var body: some View {
        ZStack {
            if Self.isWaiting(session) {
                // The material blurs the video under it, which is a UIKit view that a SwiftUI blur
                // can't reach. Before the first picture the video is black, so it shows as a dim tile.
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay { ProgressView().tint(.white) }
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: Self.isWaiting(session))
    }
}
