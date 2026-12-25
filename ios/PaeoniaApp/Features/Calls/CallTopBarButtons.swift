import SwiftUI

/// The photo button, Together and a ••• menu, at the top right of the call screen while the call is under
/// way. Together opens its cards (`callTogetherMenu`). The menu holds Share your screen and Sleep mode, so
/// the bar stays calm and the call's buttons keep room for five on the smallest phone. While a video shows,
/// the shutter on the left takes a photo of the stage as the person arranged it for a new memory
/// (`CallPhotoLayout`), and falls to the top trailing corner when the rest hides.
/// Share asks the system's picker, and the call shares only once the person picks there. While they share,
/// the ••• button is white and Share says so, and a tap stops it, as it cancels a share that is still starting.
/// While the partner shares, a new share takes over and the partner's stops (`CallTurns`), so the item says so
/// under its name. Sleep mode darkens both phones (`CallSleepScreen`), which then covers this row, and says so
/// under its name too. A voice call has the quiet screen there as well, which leaves only the ••• button up here.
struct CallTopBarButtons: View {
    static let shareSymbol = "rectangle.inset.filled.and.person.filled"

    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    /// What a photo shows, or nil while no video has a picture to take.
    let photo: CallPhotoLayout?
    let openTogether: () -> Void
    /// Together and the ••• menu show with the call's buttons. The photo button always shows.
    let showsMenu: Bool
    /// Moves the photo button from the bar to its piece while the rest hides (`CallOverlayChrome.shift`).
    var captureOffset = CGSize.zero
    /// Told when the ••• menu opens and closes, so the controls stay while it is open.
    var setMenuOpen: (Bool) -> Void = { _ in }
    /// A tap on the photo button, which starts the controls' wait to hide over.
    var touched: () -> Void = {}

    @Environment(\.displayScale) private var displayScale

    private var takesOverPartnersShare: Bool {
        session.isPartnerSharingScreen && session.screenShare == .off
    }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if let photo {
                Button {
                    engine.takePhoto(photo, scale: displayScale)
                    touched()
                } label: {
                    Image(systemName: "camera.shutter.button")
                        .font(.system(size: 17, weight: .semibold))
                        .callTurned()
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
                .accessibilityLabel(Text(.callsTakePhoto))
                .accessibilityHint(Text(.callsTakePhotoHint(partnerName)))
                .offset(captureOffset)
                .accessibilityIdentifier("calls.takePhoto")
            }
            // The menu doesn't fade like a button does, so both leave, and the photo button keeps its place.
            if showsMenu {
                if !session.showsQuiet {
                    togetherButton
                        .transition(.opacity)
                }
                moreMenu
                    .transition(.opacity)
            } else {
                Color.clear.frame(
                    width: PaeoniaSpacing.compactButtonHeight * 2 + PaeoniaSpacing.space8,
                    height: PaeoniaSpacing.compactButtonHeight)
            }
        }
    }

    private var togetherButton: some View {
        Button(action: openTogether) {
            Image(systemName: "arcade.stick.console")
                .font(.system(size: 17, weight: .semibold))
                .callTurned()
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(.callsControlTogether))
        .accessibilityIdentifier("calls.together")
    }

    private var moreMenu: some View {
        // The UIKit menu owns the whole touch target and its accessibility label.
        Image(systemName: "ellipsis")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(session.isSharingScreen ? Color.paeoniaTextInverse : Color.paeoniaTextPrimary)
            .callTurned()
            .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
            .background {
                if session.isSharingScreen { Circle().fill(.white) }
            }
            .paeoniaGlassEffect(.regular, in: Circle())
            .accessibilityHidden(true)
            .overlay {
                CallMoreMenu(label: String(localized: .callsMore), items: menuItems, setOpen: setMenuOpen)
            }
    }

    private var menuItems: [CallMoreMenu.Item] {
        var items = [
            CallMoreMenu.Item(
                title: String(localized: shareLabel), symbol: Self.shareSymbol, identifier: "calls.shareScreen",
                subtitle: shareSubtitle.map { String(localized: $0) }
            ) {
                switch session.screenShare {
                // A share that is starting can be stuck, so it stops like one that runs.
                case .on, .starting: engine.stopScreenShare()
                case .off: engine.startScreenShare()
                }
            },
            CallMoreMenu.Item(
                title: String(localized: .callsSleepTurnOn), symbol: "moon.fill", identifier: "calls.sleep",
                subtitle: String(localized: session.screenShare == .off
                    ? .callsSleepTurnOnSubtitle : .callsSleepTurnOnSharingSubtitle)
            ) { engine.setSleepMode(true) },
        ]
        if session.quiet.isOn {
            items.insert(CallMoreMenu.Item(
                title: String(localized: .callsQuietTurnOff), symbol: CallQuietSymbol.turnOff,
                identifier: "calls.quiet.turnOff"
            ) { engine.setQuietScreen(false) }, at: 0)
        } else if session.mayGoQuiet {
            items.insert(CallMoreMenu.Item(
                title: String(localized: .callsQuietTurnOn), symbol: CallQuietSymbol.turnOn,
                identifier: "calls.quiet.turnOn", subtitle: String(localized: .callsQuietTurnOnSubtitle)
            ) { engine.setQuietScreen(true) }, at: 1)
        }
        // This person woke up on this phone, and the partner's may still be asleep.
        if session.sleep.isOn {
            items.append(CallMoreMenu.Item(
                title: String(localized: .callsSleepTurnOffForBoth), symbol: "sun.max.fill",
                identifier: "calls.sleep.turnOffForBoth"
            ) { engine.setSleepMode(false) })
        }
        return items
    }

    private var shareLabel: LocalizedStringResource {
        switch session.screenShare {
        case .on, .starting: .callsSharingStopAccessibilityLabel
        case .off: .callsShareScreen
        }
    }

    private var shareSubtitle: LocalizedStringResource? {
        if session.screenShare == .starting { return .callsShareScreenStarting }
        return takesOverPartnersShare ? .callsShareScreenPartnerSharingHint(partnerName) : nil
    }
}
