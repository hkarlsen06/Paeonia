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

/// Turns the call, or turns it back. It sits above the controls at the edge that is the bottom the
/// way the phone is held, and stands upright that way. It stays in one place either way, so a
/// second tap undoes the first.
struct CallTurnButton: View {
    let choice: CallTurnChoice
    let controlsHeight: CGFloat
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: choice.turnsBack ? "arrow.uturn.backward" : "rectangle.portrait.rotate")
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(choice.turn.angle)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(choice.turnsBack ? .callsTurnBack : .callsTurnWithPhone))
        .accessibilityIdentifier("calls.turnWithPhone")
        .transition(.scale(scale: 0.6).combined(with: .opacity))
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.bottom, controlsHeight + PaeoniaSpacing.space24 + PaeoniaSpacing.space16)
        .frame(
            maxWidth: .infinity, maxHeight: .infinity,
            alignment: choice.turn == .right ? .bottomLeading : .bottomTrailing)
    }
}
