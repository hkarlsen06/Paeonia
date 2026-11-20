import SwiftUI

/// Where the partner is, as a small badge for the bottom trailing corner of their face: the game's
/// picture, a pencil for the drawing or a chat bubble. Nothing while they are elsewhere in the app.
/// The partner's avatar wears it, and the call's bubble while it covers the avatar. A tap on it
/// goes there, and the face or the bubble under it offers the same as a VoiceOver action. The full
/// call screen wears it too, as a button of its own (`CallPlaceBadge`).
///
/// The face or the bubble handles that tap and asks `tapTarget(_:contains:)` where it landed. A
/// gesture on the badge itself also took taps on the middle of the face beside it, because SwiftUI
/// gives a touch near a view on top to that view.
struct PresencePlaceBadge: View {
    let place: PresencePlace
    /// Hears where the badge takes taps, in global coordinates, for the view under it and the call
    /// overlay's window. Nil while this person is there too, which leaves the badge a picture.
    var tapFrameChanged: ((CGRect) -> Void)?
    /// How much bigger than on the avatar it draws, for a bigger face.
    var scale: CGFloat = 1

    /// Whether `point` is in the round tap target that fills `frame`, both in global coordinates.
    static func tapTarget(_ frame: CGRect, contains point: CGPoint) -> Bool {
        hypot(point.x - frame.midX, point.y - frame.midY) <= frame.width / 2
    }

    var body: some View {
        if let tapFrameChanged {
            picture
                .contentShape(BadgeTapCircle())
                .onGeometryChange(for: CGRect.self) {
                    BadgeTapCircle.frame(around: $0.frame(in: .global))
                } action: { tapFrameChanged($0) }
        } else {
            picture
        }
    }

    private func symbolBadge(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 10 * scale, weight: .semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(width: 20 * scale, height: 20 * scale)
            .background(.paeoniaSurfacePrimary, in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var picture: some View {
        switch place {
        case let .playing(kind):
            // The pictures are rectangles, so they get a size whose corners stay inside the circle.
            PaeoniaBannerGameIcon(kind: kind)
                .frame(width: 16 * scale, height: 16 * scale)
                .padding(PaeoniaSpacing.space4 * scale)
                .background(.paeoniaSurfacePrimary, in: Circle())
        case .drawing:
            symbolBadge("pencil")
        case .chatting:
            symbolBadge("bubble.left.fill")
        case .here:
            EmptyView()
        }
    }
}

/// A circle 44 points across around the badge, the smallest tap target Apple's Human Interface
/// Guidelines allow. Its center sits past the badge's, away from the face or the video the badge
/// hangs on, so a tap on the middle of the face still opens the face's toolbar.
nonisolated private struct BadgeTapCircle: Shape {
    static let size: CGFloat = 44
    /// How far down and toward the trailing edge the circle's center is from the badge's.
    static let outward: CGFloat = 6

    static func frame(around rect: CGRect) -> CGRect {
        let side = max(size, rect.width, rect.height)
        return CGRect(
            x: rect.midX + outward - side / 2, y: rect.midY + outward - side / 2, width: side, height: side)
    }

    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: Self.frame(around: rect))
    }
}
