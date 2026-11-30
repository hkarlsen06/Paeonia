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

    /// The screen's size, as the person sees it.
    func asSeen(_ size: CGSize) -> CGSize {
        isSideways ? CGSize(width: size.height, height: size.width) : size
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

/// The call screen's turn button while Portrait Orientation Lock keeps the call upright on a phone
/// held another way (`CallHoldSensor.choice`).
nonisolated struct CallTurnChoice: Equatable, Sendable {
    /// How the call turns to follow the phone, and how the button stands upright.
    let turn: CallTurn
    /// The call follows the phone, and a tap turns it back.
    var turnsBack = false
}

/// Turns the call, or turns it back, and stands upright the way the phone is held. Upright it ends
/// the pill's row, and turned it ends the row along the top edge, at the same spot on the screen, so
/// a second tap undoes the first (`CallScreen`).
struct CallTurnButton: View {
    let choice: CallTurnChoice
    /// How far the row it sits in already turns.
    var rowTurn = CallTurn.none
    let toggle: () -> Void

    /// The end of the upright pill's row that turns into the top edge's end beside the controls.
    static func edge(for choice: CallTurnChoice) -> HorizontalEdge {
        choice.turn == .right ? .leading : .trailing
    }

    var body: some View {
        Button(action: toggle) {
            Image(systemName: choice.turnsBack ? "arrow.uturn.backward" : "rectangle.portrait.rotate")
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(choice.turn.angle.degrees - rowTurn.angle.degrees))
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(choice.turnsBack ? .callsTurnBack : .callsTurnWithPhone))
        .accessibilityIdentifier("calls.turnWithPhone")
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }
}

/// On a phone on its side, the partner's name, the call's status and the pill run along the edge that
/// is the top to the person, with a scrim of their own, and the previews keep out of it
/// (`CallStageLayout.margins`). The turn button ends the row beside the controls, where it sat at the
/// end of the upright pill's row.
struct CallTurnedTitle<Title: View>: View {
    let turn: CallTurn
    /// Where the row may run, on screen. It starts under the chevron's row and ends at the upright
    /// pill's row.
    let margins: EdgeInsets
    /// The name and the scrim hide with the controls. The pill and the turn button stay.
    let showsHUD: Bool
    let hasScrim: Bool
    let placePill: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void
    let turnChoice: CallTurnChoice?
    let toggleTurn: () -> Void
    /// A name over a status line, which marks the gap between them (`VerticalAlignment.callTitleMiddle`).
    @ViewBuilder let title: Title

    var body: some View {
        GeometryReader { proxy in
            let seen = turn.asSeen(proxy.size)
            let insets = turn.asSeen(margins)
            ZStack(alignment: .top) {
                if hasScrim {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 160)
                        .opacity(showsHUD ? 1 : 0)
                        .allowsHitTesting(false)
                }
                HStack(alignment: .callTitleMiddle, spacing: PaeoniaSpacing.space12) {
                    if turn == .right { button }
                    title
                        .opacity(showsHUD ? 1 : 0)
                        .accessibilityHidden(!showsHUD)
                    if let placePill {
                        CallPlacePill(content: placePill, open: openPlace)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    if turn == .left { button }
                }
                .frame(
                    height: PaeoniaSpacing.compactButtonHeight,
                    alignment: Alignment(horizontal: .center, vertical: .callTitleMiddle))
                .padding(EdgeInsets(top: insets.top, leading: insets.leading, bottom: 0, trailing: insets.trailing))
            }
            .frame(width: seen.width, height: seen.height, alignment: .top)
            .rotationEffect(turn.angle)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private var button: some View {
        if let turnChoice {
            CallTurnButton(choice: turnChoice, rowTurn: turn, toggle: toggleTurn)
        }
    }
}

extension VerticalAlignment {
    /// The middle of the turned top edge's row, which the pill, the turn button and the gap between the
    /// partner's name and the call's status line up on. Anything else lines up by its own middle.
    static let callTitleMiddle = VerticalAlignment(CallTitleMiddle.self)

    private enum CallTitleMiddle: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }
}
