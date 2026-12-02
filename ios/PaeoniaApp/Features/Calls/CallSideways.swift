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

/// The partner's shared screen as this person turned it. The partner's phone says how it lies from the screen it
/// shares, because only this person can see whether the app on it is drawn sideways (`CallScreenCapture`). While
/// it lies on its side the stage offers to turn the share. After a tap the share follows how it lies until it is
/// upright again, as the call's own turn follows the phone (`CallHoldSensor.toggleTurn`).
nonisolated struct CallSharedScreenTurn: Equatable, Sendable {
    /// How the partner's phone lies from the screen it shares, as their phone last said.
    private(set) var sideways = CallTurn.none
    private(set) var isTurned = false

    /// How the share shows here: drawn upright on a phone turned this way.
    var shown: CallTurn {
        isTurned ? sideways : .none
    }

    /// The button on the shared screen, while the partner's phone lies on its side. The share's picture turns
    /// with the stage, so its symbol needs no turn of its own.
    var choice: CallTurnChoice? {
        sideways == .none ? nil : CallTurnChoice(turn: .none, turnsBack: isTurned)
    }

    /// An upright phone ends the turn, so the next time it lies on its side the stage asks again.
    mutating func heard(_ sideways: CallTurn) {
        self.sideways = sideways
        if sideways == .none { isTurned = false }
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

private nonisolated let callTurnedHUDSpace = "callTurnedHUD"

/// On a phone on its side, the top bar runs along the edge that is the top to the person, across both
/// pictures: the minimize button, the partner's name, the call's status and the pill, then the photo button and the ••• menu.
/// While the controls hide, the person's camera group that stays runs along the edge that is the bottom, as long and
/// in the order it has upright. The previews keep out of both (`CallHiddenCorners.margins`).
struct CallTurnedHUD<Title: View, Buttons: View, Row: View>: View {
    let turn: CallTurn
    /// Where the rows may run, on screen. They start under the chevron's row and end at the upright pill's
    /// row.
    let margins: EdgeInsets
    /// The name and the scrim hide with the controls. The pill, and what `buttons` and `row`
    /// keep showing, stay and fall to the corner and the bottom edge (`fallen`).
    let showsHUD: Bool
    let hasScrim: Bool
    /// While the controls hide: what stays falls to the top trailing corner and the bottom edge
    /// (`CallHiddenCorners`). Nil while they show.
    let fallen: Fallen?
    let placePill: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void
    /// Where the camera row and the pill that falls above it center along the edge that is the bottom, from
    /// the leading edge as the person sees it (`CallHiddenCorners.center`).
    let rowCenter: CGFloat
    /// How big the pill is drawn, for the previews to keep clear of it.
    @Binding var pillSize: CGSize
    /// A name over a status line, which marks the gap between them (`VerticalAlignment.callTitleMiddle`).
    @ViewBuilder let title: Title
    /// The photo button and the menu, given the photo button's offset to its corner.
    @ViewBuilder let buttons: (CGSize) -> Buttons
    /// The person's camera group while it stays, which `CallCameraControls` lays out. Empty without one.
    @ViewBuilder let row: Row

    struct Fallen: Equatable {
        let kept: CallKept
        let displayRadius: CGFloat
    }

    @State private var shownPill = CGRect.zero

    var body: some View {
        GeometryReader { proxy in
            let seen = turn.asSeen(proxy.size)
            let insets = turn.asSeen(margins)
            ZStack(alignment: .top) {
                if hasScrim {
                    LinearGradient(
                        colors: [.black.opacity(CallScrim.top), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: CallScrim.topHeight)
                        .opacity(showsHUD ? 1 : 0)
                        .allowsHitTesting(false)
                }
                topBar(in: seen)
                    .frame(
                        height: PaeoniaSpacing.compactButtonHeight,
                        alignment: Alignment(horizontal: .center, vertical: .callTitleMiddle))
                    .padding(EdgeInsets(top: insets.top, leading: insets.leading, bottom: 0, trailing: insets.trailing))
                row
                    .frame(width: CallHiddenCorners.groupLength(screen: seen))
                    .position(x: rowCenter, y: seen.height - insets.bottom - CallHiddenCorners.button / 2)
            }
            .frame(width: seen.width, height: seen.height, alignment: .top)
            .coordinateSpace(.named(callTurnedHUDSpace))
            .rotationEffect(turn.angle)
            // The rotation above turns everything in it, so a symbol must not turn again (`callTurned()`).
            .environment(\.callTurn, .none)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
    }

    private func topBar(in seen: CGSize) -> some View {
        let insets = turn.asSeen(margins)
        return HStack(alignment: .callTitleMiddle, spacing: PaeoniaSpacing.space12) {
            title
                .opacity(showsHUD ? 1 : 0)
                .accessibilityHidden(!showsHUD)
            if let placePill {
                // The slot measures where the bar puts the pill, which the offset does not move.
                ZStack {
                    CallPlacePill(content: placePill, open: openPlace)
                        // It shows only over the video while the controls hide, so it never draws glass.
                        .environment(\.paeoniaGlassMode, .plain)
                        .offset(pillOffset(in: seen))
                }
                .transition(.opacity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(callTurnedHUDSpace)) } action: {
                    shownPill = $0
                    pillSize = $0.size
                }
            }
            Spacer(minLength: 0)
            buttons(captureOffset(trailing: insets.trailing, top: insets.top))
        }
    }

    /// The pill falls to the bottom edge, centered above the camera group that stays, or in the middle.
    private func pillOffset(in seen: CGSize) -> CGSize {
        guard let fallen, shownPill.width > 0 else { return .zero }
        let slider = fallen.kept.slider
        let bottom = seen.height - CallHiddenCorners.edge - (slider ? CallHiddenCorners.sliderRoom : 0)
            + PresencePlacePill.tapMargin
        return CGSize(width: (slider ? rowCenter : seen.width / 2) - shownPill.midX, height: bottom - shownPill.maxY)
    }

    /// Where the photo button falls to, the top trailing corner as the person sees it.
    private func captureOffset(trailing: CGFloat, top: CGFloat) -> CGSize {
        guard let fallen else { return .zero }
        return CallHiddenCorners.captureOffset(
            trailing: trailing + CallHiddenCorners.button + PaeoniaSpacing.space8, top: top,
            displayRadius: fallen.displayRadius)
    }
}

/// The dark edges over the big video, so the name and the buttons stay readable. FaceTime's controls sit
/// over the picture with almost none, so these are only as dark as a bright picture needs for white
/// symbols (measured 2026-11-30: from 0.55 at the top and 0.60 at the bottom before).
nonisolated enum CallScrim {
    static let top = 0.2
    static let bottom = 0.25
    static let topHeight: CGFloat = 150
    static let bottomHeight: CGFloat = 220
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
