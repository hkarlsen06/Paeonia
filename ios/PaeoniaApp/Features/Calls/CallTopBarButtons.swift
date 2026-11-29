import SwiftUI

/// Share your screen and Message, at the top right of the call screen while the call is under way.
/// Message sits in the corner, as on the partner's avatar, and Share sits left of it, so the row of
/// buttons at the bottom keeps room for five on the smallest phone. Share asks the system's picker,
/// and the call shares only once the person picks there. While the share starts the button spins and
/// takes no tap. While they share the button is white, and a tap stops it. While the partner shares,
/// a new share takes over and the partner's stops (`CallShareTurns`), so VoiceOver says so. While the
/// partner's camera sends, a shutter left of Share takes a photo of it for a new memory. A moon left
/// of Share turns on sleep mode for both phones (`CallSleepScreen`), which then covers this row.
struct CallTopBarButtons: View {
    static let shareSymbol = "rectangle.inset.filled.and.person.filled"

    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    /// Where the person's own camera shows, which is where the photo puts it.
    let previewCorner: CallPreviewCorner
    let canOpenChat: Bool
    let openChat: () -> Void

    @Namespace private var glassNamespace

    private var takesOverPartnersShare: Bool {
        session.isPartnerSharingScreen && (session.screenShare == .off || session.screenShare == .failed)
    }

    private var canTakePhoto: Bool {
        session.partnerCamera == .on && session.partnerVideoAspectRatio != nil
    }

    var body: some View {
        // The shutter's glass grows out of the moon's when the partner's camera comes on.
        GlassEffectContainer {
            buttons
        }
    }

    private var buttons: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if canTakePhoto {
                Button {
                    engine.takePhoto(corner: previewCorner)
                } label: {
                    Image(systemName: "camera.shutter.button")
                        .font(.system(size: 17, weight: .semibold))
                        .callTurned()
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .accessibilityLabel(Text(.callsTakePhoto(partnerName)))
                .accessibilityHint(Text(.callsTakePhotoHint(partnerName)))
                .glassEffectID("photo", in: glassNamespace)
                .accessibilityIdentifier("calls.takePhoto")
            }

            sleepButton

            shareButton

            if canOpenChat {
                Button(action: openChat) {
                    Image(systemName: "bubble.left.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .callTurned()
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .glassEffectID("chat", in: glassNamespace)
                .accessibilityLabel(Text(.callsOpenChat))
                .accessibilityIdentifier("calls.openChat")
            }
        }
    }

    private var sleepButton: some View {
        Button {
            engine.setSleepMode(true)
        } label: {
            Image(systemName: "moon.fill")
                .font(.system(size: 16, weight: .semibold))
                .callTurned()
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .glassEffectID("sleep", in: glassNamespace)
        .accessibilityLabel(Text(.callsSleepTurnOn))
        .accessibilityHint(Text(.callsSleepTurnOnHint))
        .accessibilityIdentifier("calls.sleep")
    }

    private var shareButton: some View {
        Button {
            switch session.screenShare {
            case .on: engine.stopScreenShare()
            case .off, .failed: engine.startScreenShare()
            case .starting: break
            }
        } label: {
            ZStack {
                if session.screenShare == .starting {
                    ProgressView()
                        .tint(.paeoniaTextPrimary)
                } else {
                    Image(systemName: Self.shareSymbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(session.isSharingScreen
                            ? Color.paeoniaTextInverse : Color.paeoniaTextPrimary)
                        .contentTransition(.symbolEffect(.replace))
                        .callTurned()
                }
            }
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(
            face: PaeoniaSpacing.compactButtonHeight,
            glass: session.isSharingScreen ? .regular.tint(.white) : .regular))
        .glassEffectID("share", in: glassNamespace)
        .accessibilityLabel(Text(shareLabel))
        .accessibilityHint(
            takesOverPartnersShare ? Text(.callsShareScreenPartnerSharingHint(partnerName)) : Text(verbatim: ""))
        .accessibilityIdentifier("calls.shareScreen")
    }

    private var shareLabel: LocalizedStringResource {
        switch session.screenShare {
        case .on: .callsSharingStopAccessibilityLabel
        case .starting: .callsShareScreenStarting
        case .off, .failed: .callsShareScreen
        }
    }
}
