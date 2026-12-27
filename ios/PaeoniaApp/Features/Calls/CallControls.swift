import SwiftUI
import UIKit

/// The row of round buttons at the bottom of the call screen in every call: mute, speaker (or the
/// system's picker with AirPods, a car, or on an iPad), camera, Message and end. Message opens "Just us"
/// with the call in its bubble, and waits greyed while the chat can't open. The person's camera row, with flip,
/// sits above it (`CallCameraControls`).
struct CallControls: View {
    let session: CallSession
    let engine: any CallEngineActions
    /// Opens "Just us", or nil while it can't open.
    let openChat: (() -> Void)?

    @Environment(\.callTurn) private var turn

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            CallControlButton(
                systemImage: session.isMuted ? "mic.slash.fill" : "mic.fill",
                title: .callsControlMute, isOn: session.isMuted, identifier: "calls.mute", fillsWidth: false
            ) { engine.setMuted(!session.isMuted) }

            Spacer(minLength: 0)

            speaker

            Spacer(minLength: 0)

            CallControlButton(
                systemImage: session.camera.isOn ? "video.fill" : "video.slash.fill",
                title: .callsControlCamera, isOn: session.camera.isOn, identifier: "calls.camera", fillsWidth: false
            ) { engine.setCameraOn(!session.camera.isOn) }

            Spacer(minLength: 0)

            CallControlButton(
                systemImage: "bubble.left.fill", title: .callsControlMessage, identifier: "calls.openChat",
                fillsWidth: false, action: { openChat?() })
                .disabled(openChat == nil)

            Spacer(minLength: 0)

            CallControlButton(
                systemImage: "phone.down.fill", title: .callsControlEnd, fill: .paeoniaDestructive,
                identifier: "calls.end",
                fillsWidth: false
            ) { engine.end() }
        }
    }

    /// Where the sound plays while only the system's picker can move it: AirPods, a headset or a car, or an
    /// iPad's speaker, since an iPad has no earpiece for Speaker to switch to.
    private var pickedRoute: String? {
        if case let .external(name) = session.audioRoute { return name }
        return UIDevice.current.userInterfaceIdiom == .pad ? String(localized: .callsControlSpeaker) : nil
    }

    @ViewBuilder
    private var speaker: some View {
        if let name = pickedRoute {
            VStack(spacing: PaeoniaSpacing.space8) {
                CallRoutePicker()
                    .callTurned()
                    .frame(width: CallControlButton.size, height: CallControlButton.size)
                    // Filled like Speaker while it is on, because the sound has left the earpiece.
                    .background(Color.paeoniaTextPrimary, in: Circle())
                    .accessibilityLabel(Text(.callsControlAudioRoute(name)))
                    .accessibilityIdentifier("calls.route")
                    .accessibilityShowsLargeContentViewer {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "airplayaudio") }
                    }
                CallControlCaption(name)
                    .frame(width: CallControlButton.size)
                    .opacity(turn.isSideways ? 0 : 1)
                    .accessibilityHidden(true)
            }
            .frame(width: CallControlButton.size)
        } else {
            CallControlButton(
                systemImage: "speaker.wave.2.fill", title: .callsControlSpeaker,
                isOn: session.audioRoute == .speaker, identifier: "calls.speaker", fillsWidth: false
            ) { engine.toggleSpeaker() }
        }
    }
}

/// Answer and decline on the call screen, for the partner's call while it rings inside the app.
/// Answer keeps this person's camera off, and a second green button, "Answer with video", turns it
/// on. Message sits beside Decline and declines with a message for "Just us": one of two ready-made
/// ones, or one the person writes.
struct CallAnswerControls: View {
    let engine: any CallEngineActions
    /// Declines and sends this message. Nil without a couple, and then Message does not show.
    var declineWithReply: ((String) -> Void)?
    var writeReply: () -> Void = {}

    var body: some View {
        // One row of round buttons, as in the call: Decline, Message, Answer, Answer with video.
        HStack(alignment: .top, spacing: 0) {
            CallControlButton(
                systemImage: "phone.down.fill", title: .callsControlDecline, fill: .paeoniaDestructive,
                identifier: "calls.decline", morphPart: .decline
            ) { engine.decline() }

            if let declineWithReply {
                CallReplyMenu(send: declineWithReply, write: writeReply)
            }

            // Both answers are green: the phone answers with this person's camera off, and the
            // camera turns it on. The camera turns on only by their own tap.
            CallControlButton(
                systemImage: "phone.fill", title: .callsControlAnswer, fill: .paeoniaSuccess,
                identifier: "calls.answer"
            ) { engine.answer(withVideo: false) }
            CallControlButton(
                systemImage: "video.fill", title: .callsControlAnswerWithVideo, fill: .paeoniaSuccess,
                identifier: "calls.answerWithVideo", morphPart: .answer
            ) { engine.answer(withVideo: true) }
        }
    }
}

/// The Message button beside Decline, and the messages it declines the call with.
private struct CallReplyMenu: View {
    @Environment(\.callTurn) private var turn

    let send: (String) -> Void
    let write: () -> Void

    var body: some View {
        Menu {
            Button {
                send(String(localized: .callsReplyCallLater))
            } label: {
                Text(.callsReplyCallLater)
            }
            Button {
                send(String(localized: .callsReplyTextMe))
            } label: {
                Text(.callsReplyTextMe)
            }
            Button(action: write) {
                Label {
                    Text(.callsReplyWrite)
                } icon: {
                    Image(systemName: "square.and.pencil").accessibilityHidden(true)
                }
            }
        } label: {
            // Drawn as `CallControlButton`, so it sits in the row like the buttons beside it.
            VStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: "message.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityHidden(true)
                    .callTurned()
                    .frame(width: CallControlButton.size, height: CallControlButton.size)
                    .background { Circle().fill(.clear).paeoniaGlassEffect(.regular.interactive(), in: Circle()) }
                CallControlCaption(String(localized: .callsReplyMenu))
                    .opacity(turn.isSideways ? 0 : 1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .accessibilityShowsLargeContentViewer {
            Label { Text(.callsReplyMenu) } icon: { Image(systemName: "message.fill") }
        }
        .accessibilityLabel(Text(.callsReplyMenuAccessibilityLabel))
        .accessibilityIdentifier("calls.declineWithMessage")
    }
}

/// The box where the person writes their own message to decline the call with.
struct CallReplyWriter: ViewModifier {
    @Binding var isPresented: Bool
    let partnerName: String
    let send: (String) -> Void
    /// Tells the overlay while the box is up, so the screen stays for it if the ring stops.
    let setWriting: (Bool) -> Void

    @State private var draft = ""

    func body(content: Content) -> some View {
        content
            .alert(Text(.callsReplyWriteTitle(partnerName)), isPresented: $isPresented) {
                TextField(text: $draft) { Text(.callsReplyWritePlaceholder) }
                Button {
                    send(draft)
                } label: {
                    Text(.callsReplyWriteSend)
                }
                // A blank message would leave the call ringing and send nothing.
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(role: .cancel) {} label: { Text(.commonCancel) }
            }
            .onChange(of: isPresented) { _, isWriting in
                if isWriting { draft = "" }
                setWriting(isWriting)
            }
    }
}

/// A small round call button with only its symbol, for the bubble and the ring pill.
struct CallRoundButton: View {
    let systemImage: String
    let label: LocalizedStringResource
    var size: CGFloat = PaeoniaSpacing.compactButtonHeight
    var symbolSize: CGFloat = 17
    var isOn = false
    var fill: Color?
    let identifier: String
    var morphPart: CallMorphPart?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: symbolSize, weight: .semibold))
                .foregroundStyle(isOn ? Color.paeoniaTextInverse : Color.paeoniaTextPrimary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background(fill ?? (isOn ? Color.paeoniaTextPrimary : Color.white.opacity(0.12)), in: Circle())
                .callMorph(morphPart, size: size)
                .contentShape(Circle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityShowsLargeContentViewer {
            Label { Text(label) } icon: { Image(systemName: systemImage) }
        }
        .accessibilityLabel(Text(label))
        // A switch that is on reads as selected, as on the full call screen (`CallControlButton`).
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// A round call button with its name under it. A switch that is on turns white. With the phone on
/// its side the symbol turns upright, and the name, which has no room to turn, fades out.
struct CallControlButton: View {
    nonisolated static let size: CGFloat = 60

    @Environment(\.callTurn) private var turn
    @Environment(\.isEnabled) private var isEnabled

    let systemImage: String
    let title: LocalizedStringResource
    var isOn: Bool?
    var fill: Color?
    /// A spinner stands in for the symbol and the button takes no tap, while what it starts gets
    /// ready.
    var isBusy = false
    let identifier: String
    var morphPart: CallMorphPart?
    var fillsWidth = true
    let action: () -> Void

    init(
        systemImage: String, title: LocalizedStringResource, isOn: Bool? = nil, fill: Color? = nil,
        isBusy: Bool = false, identifier: String, morphPart: CallMorphPart? = nil, fillsWidth: Bool = true,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.title = title
        self.isOn = isOn
        self.fill = fill
        self.isBusy = isBusy
        self.identifier = identifier
        self.morphPart = morphPart
        self.fillsWidth = fillsWidth
        self.action = action
    }

    var body: some View {
        Button {
            if isOn != nil { CallHaptics.switched() }
            action()
        } label: {
            VStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(isOn == true ? Color.paeoniaTextInverse : Color.paeoniaTextPrimary)
                    .contentTransition(.symbolEffect(.replace))
                    .modifier(PaeoniaButtonLoadingModifier(
                        isLoading: isBusy, spinnerColor: isOn == true ? .paeoniaTextInverse : .paeoniaTextPrimary
                    ))
                    // The button speaks for its symbol.
                    .accessibilityHidden(true)
                    .callTurned()
                    .frame(width: Self.size, height: Self.size)
                    .background { background }
                    // On the symbol, not in its background, so a `GlassEffectContainer` draws the
                    // glass under the symbol instead of over it.
                    .paeoniaGlassEffect(fill == nil && isOn != true ? .regular.interactive() : nil, in: Circle())
                    .callMorph(morphPart, size: Self.size)
                CallControlCaption(String(localized: title))
                    .opacity(turn.isSideways ? 0 : 1)
            }
            .frame(width: fillsWidth ? nil : Self.size)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(isBusy)
        .opacity(isEnabled || isBusy ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(isBusy ? Text(.commonLoading) : Text(verbatim: ""))
        .accessibilityShowsLargeContentViewer {
            Label { Text(title) } icon: { Image(systemName: systemImage) }
        }
        .accessibilityAddTraits(isOn == true ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var background: some View {
        if let fill {
            Circle().fill(fill)
        } else if isOn == true {
            Circle().fill(Color.paeoniaTextPrimary)
        }
    }
}

extension View {
    /// Keep white lettering legible on bright video without shading the picture along either edge.
    func callTextShadow() -> some View {
        shadow(color: .paeoniaShadow.paeoniaShade(.dense), radius: 2, y: 1)
    }
}

/// The five icons must stay aligned, including while the picture rotates.
/// The large content viewer shows the full name at the person's chosen size.
private struct CallControlCaption: View {
    let name: String

    init(_ name: String) {
        self.name = name
    }

    var body: some View {
        Text(verbatim: name)
            .font(PaeoniaTypography.caption.weight(.medium))
            .callTextShadow()
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            // A single word gets a little smaller instead of breaking in the middle.
            .lineLimit(name.contains(" ") ? 2 : 1)
            .minimumScaleFactor(0.7)
            .fixedSize(horizontal: false, vertical: true)
    }
}
