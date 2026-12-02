import SwiftUI

/// The photo button and a ••• menu, at the top right of the call screen while the call is under way. The
/// menu holds Share your screen, Sleep mode and Open Just us, so the bar stays calm and the call's buttons
/// keep room for five on the smallest phone. While a video shows, the shutter left of ••• takes a photo of
/// the stage as the person arranged it for a new memory (`CallPhotoLayout`), and falls to the top trailing
/// corner when the rest hides.
/// Share asks the system's picker, and the call shares only once the person picks there. While they share,
/// the ••• button is white and Share says so, and a tap stops it. While the partner shares, a new share
/// takes over and the partner's stops (`CallTurns`), so VoiceOver says so. Sleep mode darkens both phones
/// (`CallSleepScreen`), which then covers this row.
struct CallTopBarButtons: View {
    static let shareSymbol = "rectangle.inset.filled.and.person.filled"

    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    /// What a photo shows, or nil while no video has a picture to take.
    let photo: CallPhotoLayout?
    let canOpenChat: Bool
    let openChat: () -> Void
    /// The ••• menu shows with the call's buttons. The photo button always shows.
    let showsMenu: Bool
    /// Moves the photo button from the bar to the top trailing corner while the rest hides
    /// (`CallHiddenCorners.captureOffset`).
    var captureOffset = CGSize.zero
    /// Told when the ••• menu opens and closes, so the controls stay while it is open.
    var setMenuOpen: (Bool) -> Void = { _ in }

    @Environment(\.displayScale) private var displayScale
    @Namespace private var glassNamespace

    private var takesOverPartnersShare: Bool {
        session.isPartnerSharingScreen && (session.screenShare == .off || session.screenShare == .failed)
    }

    var body: some View {
        // The shutter's glass grows out of the menu's when the first video comes on.
        GlassEffectContainer {
            HStack(spacing: PaeoniaSpacing.space8) {
                if let photo {
                    Button {
                        engine.takePhoto(photo, scale: displayScale)
                    } label: {
                        Image(systemName: "camera.shutter.button")
                            .font(.system(size: 17, weight: .semibold))
                            .callTurned()
                    }
                    .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                    // Alone over the video while the rest hides, without glass (`PaeoniaGlassMode`).
                    .environment(\.paeoniaGlassMode, showsMenu ? .glass : .plain)
                    .accessibilityLabel(Text(.callsTakePhoto))
                    .accessibilityHint(Text(.callsTakePhotoHint(partnerName)))
                    .glassEffectID("photo", in: glassNamespace)
                    .offset(captureOffset)
                    .accessibilityIdentifier("calls.takePhoto")
                }
                // The menu doesn't fade like a button does, so it leaves, and the photo button keeps its place.
                if showsMenu {
                    moreMenu
                        .transition(.opacity)
                } else {
                    Color.clear.frame(
                        width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                }
            }
        }
    }

    private var moreMenu: some View {
        // The glass circle only draws; the menu's UIKit button over it takes the taps and reads to VoiceOver.
        Button {} label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(session.isSharingScreen ? Color.paeoniaTextInverse : Color.paeoniaTextPrimary)
                .callTurned()
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(
            face: PaeoniaSpacing.compactButtonHeight,
            glass: session.isSharingScreen ? .regular.tint(.white) : .regular))
        .glassEffectID("more", in: glassNamespace)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .overlay {
            CallMoreMenu(label: String(localized: .callsMore), items: menuItems, setOpen: setMenuOpen)
        }
    }

    private var menuItems: [CallMoreMenu.Item] {
        var items = [
            CallMoreMenu.Item(
                title: String(localized: shareLabel), symbol: Self.shareSymbol, identifier: "calls.shareScreen",
                hint: takesOverPartnersShare
                    ? String(localized: .callsShareScreenPartnerSharingHint(partnerName)) : nil,
                isEnabled: session.screenShare != .starting
            ) {
                switch session.screenShare {
                case .on: engine.stopScreenShare()
                case .off, .failed: engine.startScreenShare()
                case .starting: break
                }
            },
            CallMoreMenu.Item(
                title: String(localized: .callsSleepTurnOn), symbol: "moon.fill", identifier: "calls.sleep",
                hint: String(localized: .callsSleepTurnOnHint)
            ) { engine.setSleepMode(true) },
        ]
        if canOpenChat {
            items.append(CallMoreMenu.Item(
                title: String(localized: .callsOpenChat), symbol: "bubble.left.fill", identifier: "calls.openChat",
                action: openChat))
        }
        return items
    }

    private var shareLabel: LocalizedStringResource {
        switch session.screenShare {
        case .on: .callsSharingStopAccessibilityLabel
        case .starting: .callsShareScreenStarting
        case .off, .failed: .callsShareScreen
        }
    }
}
