import SwiftUI

/// The call's buttons, which rest as one wide Mute button on the quiet screen until a touch beside it brings them
/// back (`CallQuietReveal`). They never rest for a person who uses VoiceOver, Switch Control or Extra controls, as no
/// call's buttons hide for them.
struct CallQuietControls<Row: View>: View {
    let session: CallSession
    let engine: any CallEngineActions
    let partnerName: String
    let reveal: CallQuietReveal
    @ViewBuilder let row: Row

    @AccessibilityPresentation(.controls) private var keepsButtons
    @Environment(\.callScreenPins) private var pins

    /// A script's pin says to ignore an accessibility client (`CallHUDPin`).
    private var keepsRow: Bool {
        !session.showsQuiet || pins.quietControlsShown || (pins.hud == nil && keepsButtons)
    }

    private var showsRow: Bool { keepsRow || reveal.showsButtons }

    var body: some View {
        ZStack(alignment: Alignment(horizontal: .center, vertical: .quietButton)) {
            if session.showsQuiet {
                CallQuietMicrophoneButton(microphone: session.quietMicrophone, partnerName: partnerName) {
                    engine.setMuted(!session.isMuted)
                }
                .opacity(showsRow ? 0 : 1)
                .allowsHitTesting(!showsRow && reveal.takesTouches)
                .accessibilityHidden(showsRow)
                // It is a little taller than the round buttons, and takes no more room, so the picture stays put.
                .padding(.top, (CallControlButton.size - CallQuietMicrophoneButton.height) / 2)
                .alignmentGuide(.quietButton) { $0[.bottom] }
                .transition(.opacity)
            }
            // A tap on one of the row's own buttons only keeps the row up longer.
            // swiftlint:disable:next accessibility_trait_for_button
            row
                // The middle of the wide button is the middle of the round ones.
                .alignmentGuide(.quietButton) {
                    $0[.top] + (CallControlButton.size + CallQuietMicrophoneButton.height) / 2
                }
                .opacity(showsRow ? 1 : 0)
                .allowsHitTesting(keepsRow || (showsRow && reveal.takesTouches))
                .accessibilityHidden(!showsRow)
                .simultaneousGesture(TapGesture().onEnded { if reveal.showsButtons { reveal.show() } })
        }
    }
}

private extension VerticalAlignment {
    /// The lower edge of the wide button, so it grows upward with large text and the round buttons stay in place.
    enum QuietButton: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.bottom] }
    }

    static let quietButton = VerticalAlignment(QuietButton.self)
}

/// The Mute button of `CallControls` as one wide button, which says in words whether the partner can hear this person
/// and what a touch does. Pink means that they can. It asks for the same, taps the hand the same and reads the same to
/// VoiceOver as that button.
struct CallQuietMicrophoneButton: View {
    nonisolated static let height: CGFloat = 68

    let microphone: CallQuietMicrophone
    let partnerName: String
    let action: () -> Void

    private static let shape = RoundedRectangle(cornerRadius: height / 2, style: .continuous)

    private var symbol: String { microphone == .off ? "mic.slash.fill" : "mic.fill" }

    var body: some View {
        Button {
            CallHaptics.switched()
            action()
        } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(look.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
                    .frame(width: 46, height: 46)
                    .background(look.disc, in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(microphone.title(partnerName: partnerName))
                        .font(PaeoniaTypography.bodyEmphasis)
                    Text(microphone.hint)
                        .font(.subheadline)
                        .opacity(look.hint)
                }
                .foregroundStyle(look.text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.leading, (Self.height - 46) / 2)
            .padding(.trailing, PaeoniaSpacing.space24)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(maxWidth: .infinity, minHeight: Self.height)
            .background { ground }
            .contentShape(Self.shape)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .animation(PaeoniaMotion.easeOut(duration: 0.3), value: microphone)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.callsControlMute))
        // Voice Control also answers to the words on it.
        .accessibilityInputLabels([Text(.callsControlMute), Text(microphone.title(partnerName: partnerName))])
        .accessibilityShowsLargeContentViewer {
            Label { Text(.callsControlMute) } icon: { Image(systemName: symbol) }
        }
        .accessibilityAddTraits(microphone == .off ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("calls.quiet.microphone")
    }

    private var ground: some View {
        ZStack {
            Self.shape.fill(PaeoniaPalette.plum)
            lit.opacity(microphone == .heard ? 1 : 0)
            Self.shape.strokeBorder(look.edge, lineWidth: 1.5)
        }
        .shadow(color: PaeoniaPalette.pink.opacity(look.glow), radius: 28)
    }

    private var lit: some View {
        Self.shape.fill(LinearGradient(
            colors: [PaeoniaPalette.petalLight, PaeoniaPalette.petalPressed], startPoint: .top, endPoint: .bottom))
    }

    private struct Look {
        let text: Color, symbol: Color, disc: Color, edge: Color
        let hint: Double
        var glow = 0.0
    }

    private var look: Look {
        let light = PaeoniaPalette.blush
        return switch microphone {
        case .off:
            Look(text: light.paeoniaShade(.dense), symbol: light.paeoniaShade(.dense),
                 disc: light.paeoniaShade(.faint), edge: light.paeoniaShade(.subtle), hint: 0.75)
        case .onUnheard:
            Look(text: light, symbol: light, disc: light.paeoniaShade(.subtle), edge: light.paeoniaShade(.medium),
                 hint: 0.8)
        case .heard:
            Look(text: PaeoniaPalette.plumDeep, symbol: PaeoniaPalette.petalPale, disc: PaeoniaPalette.plumDeep,
                 edge: .clear, hint: 0.9, glow: 0.4)
        }
    }
}
