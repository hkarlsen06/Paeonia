import SwiftUI
import UIKit

/// How far the phone is turned from the way the screen is drawn, in quarter turns. The app stays
/// upright on an iPhone, so a phone held on its side is a quarter turn from it. An iPad turns its
/// screen itself, so it stays at none.
nonisolated enum CallTurn: Int, Equatable, Sendable {
    /// The top of the phone to the left. Pictures turn clockwise to stand upright.
    case left = 1
    case none = 0
    /// The top of the phone to the right. Pictures turn counterclockwise.
    case right = -1

    var angle: Angle {
        .degrees(Double(rawValue) * 90)
    }

    var isSideways: Bool {
        self != .none
    }

    /// Where `point`, given from the middle of what the person sees, shows on the screen, measured
    /// from the screen's middle.
    func onScreen(_ point: CGPoint) -> CGPoint {
        switch self {
        case .none: point
        case .left: CGPoint(x: -point.y, y: point.x)
        case .right: CGPoint(x: point.y, y: -point.x)
        }
    }

    /// The other way round from `onScreen(_:)`.
    func asSeen(_ point: CGPoint) -> CGPoint {
        switch self {
        case .none: point
        case .left: CGPoint(x: point.y, y: -point.x)
        case .right: CGPoint(x: -point.y, y: point.x)
        }
    }

    /// The screen's margins, as the person sees them with the phone turned.
    func asSeen(_ insets: EdgeInsets) -> EdgeInsets {
        switch self {
        case .none: insets
        case .left:
            EdgeInsets(top: insets.trailing, leading: insets.top, bottom: insets.leading, trailing: insets.bottom)
        case .right:
            EdgeInsets(top: insets.leading, leading: insets.bottom, bottom: insets.trailing, trailing: insets.top)
        }
    }

    /// Margins as the person sees them, on the screen: the other way round from `asSeen(_:)`.
    func onScreen(_ insets: EdgeInsets) -> EdgeInsets {
        switch self {
        case .none: insets
        case .left:
            EdgeInsets(top: insets.leading, leading: insets.bottom, bottom: insets.trailing, trailing: insets.top)
        case .right:
            EdgeInsets(top: insets.trailing, leading: insets.top, bottom: insets.leading, trailing: insets.bottom)
        }
    }

    /// Where `corner`, a corner as the person sees the screen, is on the screen.
    func onScreen(_ corner: CallPreviewCorner) -> CallPreviewCorner {
        let seen = CGPoint(x: corner.horizontal == .leading ? -1 : 1, y: corner.vertical == .top ? -1 : 1)
        return CallPreviewCorner(nearest: onScreen(seen))
    }

    /// The screen's size, as the person sees it.
    func asSeen(_ size: CGSize) -> CGSize {
        isSideways ? CGSize(width: size.height, height: size.width) : size
    }

    /// Where `rect`, drawn on a screen of `display` size, shows as the person sees the screen.
    func asSeen(_ rect: CGRect, in display: CGSize) -> CGRect {
        let seen = asSeen(display)
        let middle = asSeen(CGPoint(x: rect.midX - display.width / 2, y: rect.midY - display.height / 2))
        let size = asSeen(rect.size)
        return CGRect(
            x: seen.width / 2 + middle.x - size.width / 2, y: seen.height / 2 + middle.y - size.height / 2,
            width: size.width, height: size.height)
    }

    /// Where `rect`, given as the person sees a screen of `display` size, is on that screen: the other way round from
    /// `asSeen(_:in:)`.
    func onScreen(_ rect: CGRect, in display: CGSize) -> CGRect {
        let seen = asSeen(display)
        let middle = onScreen(CGPoint(x: rect.midX - seen.width / 2, y: rect.midY - seen.height / 2))
        let size = asSeen(rect.size)
        return CGRect(
            x: display.width / 2 + middle.x - size.width / 2, y: display.height / 2 + middle.y - size.height / 2,
            width: size.width, height: size.height)
    }

    /// The side of the screen as the person sees it that a side of the drawn screen is.
    func asSeen(_ edge: Edge) -> Edge {
        let sides: [Edge] = [.top, .trailing, .bottom, .leading]
        guard let index = sides.firstIndex(of: edge) else { return edge }
        return sides[(index + 4 - rawValue) % 4]
    }
}

extension EnvironmentValues {
    /// Pins how the phone is held, for a developer scenario's screenshot.
    @Entry var callTurnOverride: CallTurn?
    /// How the person holds the phone during a video call on the full call screen.
    @Entry var callTurn = CallTurn.none
}

extension View {
    /// Turns this control's symbol or short text to stand upright the way the phone is held.
    func callTurned() -> some View {
        modifier(CallTurnedModifier())
    }
}

private struct CallTurnedModifier: ViewModifier {
    @Environment(\.callTurn) private var turn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .rotationEffect(turn.angle)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: turn)
    }
}

/// Lays out its one view upright to the person on a phone held as `turn`, and turns it as one block: it offers
/// the view the room with its sides swapped, and takes the turned view's size, so what sits around it makes
/// room for the block as the person sees it.
struct CallTurnedBlock: Layout {
    let turn: CallTurn

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(swapped(proposal))
        return turn.isSideways ? CGSize(width: size.height, height: size.width) : size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        subviews.first?.place(at: middle, anchor: .center, proposal: swapped(ProposedViewSize(bounds.size)))
    }

    private func swapped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        turn.isSideways ? ProposedViewSize(width: proposal.height, height: proposal.width) : proposal
    }
}

/// The call screen's turn button while Portrait Orientation Lock keeps the call upright on a phone
/// held another way (`CallHoldSensor.choice`).
nonisolated struct CallTurnChoice: Equatable, Sendable {
    /// How the call turns to follow the phone, and how the button stands upright.
    let turn: CallTurn
    /// The call follows the phone, and a tap turns it back.
    var turnsBack = false
}

/// How a sharing phone lies from the screen it shares (`CallScreenCapture`), and whether the person's face said
/// so (`CallFaceHold`). Gravity can't tell an app drawn sideways from a person lying on their side with an upright
/// one, so the partner decides. A face turned with the phone looks at an app drawn sideways, so the partner's
/// screen turns the share without asking.
nonisolated struct CallShareSideways: Equatable, Sendable {
    var turn = CallTurn.none
    var isFaces = false
}

/// The partner's shared screen as this person turned it. The partner's phone says how it lies from the screen it
/// shares, because only this person can see whether the app on it is drawn sideways (`CallScreenCapture`). While
/// it lies on its side the stage offers to turn the share. After a tap the share follows how it lies until it is
/// upright again, as the call's own turn follows the phone (`CallHoldSensor.toggleTurn`). While the partner's face
/// says how it lies, the share turns by it and nothing asks.
nonisolated struct CallSharedScreenTurn: Equatable, Sendable {
    /// How the partner's phone lies from the screen it shares, as their phone last said.
    private(set) var sideways = CallTurn.none
    private(set) var isTurned = false
    private(set) var isFaces = false

    /// How the share shows here: drawn upright on a phone turned this way.
    var shown: CallTurn {
        isTurned ? sideways : .none
    }

    /// The button on the shared screen, while the partner's phone lies on its side. The share's picture turns
    /// with the stage, so its symbol needs no turn of its own.
    var choice: CallTurnChoice? {
        sideways == .none || isFaces ? nil : CallTurnChoice(turn: .none, turnsBack: isTurned)
    }

    /// An upright phone ends the turn, so the next time it lies on its side the stage asks again. A face turns it.
    mutating func heard(_ sideways: CallShareSideways) {
        self.sideways = sideways.turn
        isFaces = sideways.isFaces
        if sideways.turn == .none || sideways.isFaces { isTurned = sideways.turn != .none }
    }

    mutating func toggle() {
        guard sideways != .none else { return }
        isTurned.toggle()
    }
}

/// Turns the call, or turns it back, and stands upright the way the phone is held. It stays where the person
/// finds it on the screen, so a second tap undoes the first (`CallScreen`). On the partner's shared screen it
/// turns only that (`CallSharedScreenTurn`).
struct CallTurnButton: View {
    let choice: CallTurnChoice
    /// The partner's name while the button turns their shared screen, nil while it turns the call.
    var sharedScreenOf: String?
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: choice.turnsBack ? "arrow.uturn.backward" : "rectangle.portrait.rotate")
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(choice.turn.angle)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(sharedScreenOf == nil ? "calls.turnWithPhone" : "calls.turnSharedScreen")
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    private var label: LocalizedStringResource {
        guard let partnerName = sharedScreenOf else { return choice.turnsBack ? .callsTurnBack : .callsTurnWithPhone }
        return choice.turnsBack ? .callsPartnerScreenTurnBack(partnerName) : .callsPartnerScreenTurn(partnerName)
    }
}

/// On a phone on its side, the top bar runs along the edge that is the top to the person, across both pictures, where
/// the overlay puts it (`CallOverlayChrome.turnedBar`): the minimize button, the partner's name and the call's status,
/// then the photo button and the ••• menu.
struct CallTurnedHUD<Title: View, Buttons: View>: View {
    let turn: CallTurn
    /// Where the bar runs, as seen.
    let bar: CGRect
    /// The name and the scrim hide with the controls.
    let showsHUD: Bool
    let hasScrim: Bool
    /// A name over a status line, which marks the gap between them (`VerticalAlignment.callTitleMiddle`).
    @ViewBuilder let title: Title
    /// The photo button and the menu.
    @ViewBuilder let buttons: Buttons

    var body: some View {
        GeometryReader { proxy in
            let seen = turn.asSeen(proxy.size)
            ZStack(alignment: .topLeading) {
                if hasScrim {
                    CallScrim.top
                        .frame(width: seen.width, height: min(140, seen.height * 0.4))
                        .opacity(showsHUD ? 1 : 0)
                        .allowsHitTesting(false)
                }
                HStack(alignment: .callTitleMiddle, spacing: PaeoniaSpacing.space12) {
                    title
                        .opacity(showsHUD ? 1 : 0)
                        .accessibilityHidden(true, isEnabled: !showsHUD)
                    Spacer(minLength: 0)
                    buttons
                }
                .frame(
                    width: bar.width, height: PaeoniaSpacing.compactButtonHeight,
                    alignment: Alignment(horizontal: .center, vertical: .callTitleMiddle))
                .padding(.leading, bar.minX)
                .padding(.top, bar.minY)
            }
            .frame(width: seen.width, height: seen.height, alignment: .topLeading)
            .rotationEffect(turn.angle)
            // The rotation above turns everything in it, so a symbol must not turn again (`callTurned()`).
            .environment(\.callTurn, .none)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }
}

/// Draws a view at its piece of the call screen's overlay (`CallOverlayChrome`), given as the person sees the screen,
/// in a layer over the whole display. One that `turns` stands upright to the person, and any other is drawn as the
/// screen is, such as the rotate-screen button, whose symbol turns itself.
struct CallChromePlacement: ViewModifier {
    let rect: CGRect
    let turn: CallTurn
    let display: CGSize
    var turns = true

    func body(content: Content) -> some View {
        let onScreen = turn.onScreen(rect, in: display)
        content
            .frame(width: turns ? rect.width : onScreen.width, height: turns ? rect.height : onScreen.height)
            .rotationEffect(turns ? turn.angle : .zero)
            .environment(\.callTurn, turns ? .none : turn)
            .position(x: onScreen.midX, y: onScreen.midY)
    }
}

/// Hold the shade through the name and the timer, then fade into the camera image.
/// Starting the fade at the edge lost the text over a bright sky.
nonisolated enum CallScrim {
    private static let stops: [Gradient.Stop] = [
        .init(color: .black.paeoniaShade(.strong), location: 0),
        .init(color: .black.paeoniaShade(.strong), location: 0.52),
        .init(color: .black.paeoniaShade(.subtle), location: 0.82),
        .init(color: .clear, location: 1),
    ]
    static let top = LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    static let bottom = LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)

    /// The fade must clear both lines even at large text sizes. When the bar turns,
    /// it draws its own shadow, leaving only the status area to cover here.
    static func edges(topInset: CGFloat, titleHeight: CGFloat?) -> some View {
        let height = titleHeight.map { max(224, (topInset + PaeoniaSpacing.space8 + $0) / 0.7) } ?? topInset
        return VStack(spacing: 0) {
            top.frame(height: height)
            Spacer(minLength: 0)
            bottom.frame(height: 172)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

extension VerticalAlignment {
    /// The middle of the turned top edge's row, which the pill and the gap between the
    /// partner's name and the call's status line up on. Anything else lines up by its own middle.
    static let callTitleMiddle = VerticalAlignment(CallTitleMiddle.self)

    private enum CallTitleMiddle: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }
}
