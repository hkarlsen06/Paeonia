import SwiftUI

/// The pill under the partner's face that says where they are: under their floating picture, the
/// call's bubble, the call's video window and on the full call screen. A tap goes there.
struct PresencePlacePill: View {
    nonisolated enum Content: Equatable, Sendable {
        /// Somewhere this person is not. A tap goes there.
        case place(AppPlace, title: String)
        /// On the full call screen, while this person has it open too.
        case withYou
        /// Out of Paeonia during a call, where no picture of theirs turns gray.
        case notInApp
    }

    let content: Content
    /// Nil for a pill that is only words.
    var open: (() -> Void)?
    /// How much bigger than under the floating picture it draws, for a bigger face.
    var scale: CGFloat = 1
    /// Where the pill gets less width than its words need, the icon keeps the first line and the rest
    /// wraps under it.
    var wraps = false
    /// Only a label above or below the floating avatar points to it.
    var avatar: AvatarAnchor?
    /// The words stand beside the face in its own capsule, with no glass of their own.
    var isInCapsule = false

    nonisolated struct AvatarAnchor {
        let edge: HorizontalEdge
        let belowFace: Bool
        let faceScale: CGFloat
    }

    /// The margins give a one-line label a 44-point tap target. The floating avatar's
    /// label uses some of that room for the curve toward the face.
    nonisolated static let tapMargin: CGFloat = 8
    /// The capsule's height under the floating picture.
    nonisolated static let height: CGFloat = 28
    /// As wide as the words can be beside the face before the capsule reaches a game's score.
    private static let capsuleTextWidth: CGFloat = 84

    var body: some View {
        Group {
            if let open {
                Button(action: open) { label }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text(.presencePillAccessibilityHint))
            } else {
                label.accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("presence.pill")
    }

    @ViewBuilder
    private var label: some View {
        if isInCapsule { capsuleLabel } else { pillLabel }
    }

    private var capsuleLabel: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            icon
            WidthCap(Self.capsuleTextWidth) {
                words(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .padding(.leading, PaeoniaSpacing.space12)
        .padding(.trailing, PaeoniaSpacing.space4)
        // As wide as `PresenceNoticeWidth` makes it, and all of it takes a tap.
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: PresenceAvatar.outerSize.height)
        .contentShape(.rect)
    }

    @ViewBuilder
    private var pillLabel: some View {
        let glass = Glass.regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)).interactive(open != nil)
        let text = lines
            // The inset one line gets from the pill's height, so wrapped words keep it too.
            .padding(.vertical, (PaeoniaSpacing.space4 + PaeoniaSpacing.space2) * scale)
            // An icon has no backing of its own, so it needs room from the capsule's round end too, less
            // than words because a symbol's frame already has some.
            .padding(.leading, (hasIcon ? PaeoniaSpacing.space8 : PaeoniaSpacing.space12) * scale)
            .padding(.trailing, PaeoniaSpacing.space12 * scale)
            .frame(minHeight: Self.height * scale)
        if let avatar {
            // The toolbar scales the face inside its row. Move the glass toward the
            // visible face while keeping the entire 44-point tap target.
            let halfRow = PresenceAvatar.outerSize.height / 2
            let inset = halfRow * (1 - avatar.faceScale)
            let near: Edge.Set = avatar.belowFace ? .top : .bottom
            let far: Edge.Set = avatar.belowFace ? .bottom : .top
            text
                .padding(near, ActivityBubble.rise)
                .paeoniaGlassEffect(glass, in: ActivityBubble(avatar: avatar, halfRow: halfRow))
                .padding(near, Self.tapMargin - ActivityBubble.rise - inset)
                .padding(far, Self.tapMargin + inset)
                .contentShape(.rect)
        } else {
            text
                .paeoniaGlassEffect(glass, in: .rect(cornerRadius: Self.height * scale / 2))
                .padding(.vertical, Self.tapMargin)
                .contentShape(.rect)
        }
    }

    /// One line, or where it wraps, as many words as fit beside the icon and the rest under them. One
    /// `Text` would wrap under the icon's column and leave the room beside the icon for one short word.
    @ViewBuilder
    private var lines: some View {
        if wraps {
            let parts = title.split(separator: " ").map(String.init)
            ViewThatFits(in: .horizontal) {
                ForEach(Array(stride(from: parts.count, through: hasIcon ? 0 : 1, by: -1)), id: \.self) { count in
                    VStack(spacing: 0) {
                        firstLine(parts.prefix(count).joined(separator: " "))
                        if count < parts.count {
                            words(parts.dropFirst(count).joined(separator: " "))
                                .fixedSize(horizontal: false, vertical: true)
                                // So the split is judged by its first line alone, and the rest wraps.
                                .frame(idealWidth: 0)
                        }
                    }
                    // Wrapped, it takes all the width it gets, so its edges line up with what sets that width.
                    .frame(maxWidth: count < parts.count ? .infinity : nil)
                }
            }
        } else {
            firstLine(title)
        }
    }

    @ViewBuilder
    private func firstLine(_ text: String) -> some View {
        if text.isEmpty {
            icon
        } else {
            HStack(spacing: PaeoniaSpacing.space4 * scale) {
                // Taller than a line of words, so it takes no height of its own and every line stays as
                // tall as the next.
                if hasIcon {
                    icon.frame(height: 0)
                }
                // A place's name is short, so one line fits it whole, also while the pill's width animates.
                words(text).fixedSize()
            }
        }
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
    }

    private var title: String { content.title }

    private var hasIcon: Bool {
        content != .notInApp
    }

    @ViewBuilder
    private var icon: some View {
        switch content {
        case let .place(place, _):
            PresencePlaceIcon(place: place, side: 20 * scale)
        case .withYou:
            Image(systemName: "heart.fill")
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundStyle(.paeoniaPresence)
                .frame(width: 20 * scale, height: 20 * scale)
                .accessibilityHidden(true)
        case .notInApp:
            EmptyView()
        }
    }
}

/// A soft rise centered on the face, even when the label is much wider.
private nonisolated struct ActivityBubble: Shape {
    static let rise = PresencePlacePill.tapMargin - PaeoniaSpacing.space2
    let avatar: PresencePlacePill.AvatarAnchor
    let halfRow: CGFloat

    func path(in rect: CGRect) -> Path {
        let edge: CGRectEdge = avatar.belowFace ? .minYEdge : .maxYEdge
        let body = rect.divided(atDistance: Self.rise, from: edge).remainder
        let radius = PresencePlacePill.height / 2
        let capsule = Path(roundedRect: body, cornerRadius: radius, style: .continuous)
        let offset = min(halfRow, rect.width / 2)
        let halfWidth = min(PaeoniaSpacing.space12, offset - radius)
        guard halfWidth > 0 else { return capsule }
        let x = avatar.edge == .leading ? rect.minX + offset : rect.maxX - offset
        let base = avatar.belowFace ? body.minY : body.maxY
        let tip = avatar.belowFace ? rect.minY : rect.maxY
        var curve = Path()
        curve.move(to: CGPoint(x: x - halfWidth, y: base))
        curve.addCurve(to: CGPoint(x: x, y: tip),
                       control1: CGPoint(x: x - halfWidth / 2, y: base),
                       control2: CGPoint(x: x - halfWidth / 3, y: tip))
        curve.addCurve(to: CGPoint(x: x + halfWidth, y: base),
                       control1: CGPoint(x: x + halfWidth / 3, y: tip),
                       control2: CGPoint(x: x + halfWidth / 2, y: base))
        curve.addLine(to: CGPoint(x: x, y: body.midY))
        curve.closeSubpath()
        return capsule.union(curve)
    }
}

/// A place as a small picture: the game's picture, or a symbol for the drawing, a chat or a tab.
struct PresencePlaceIcon: View {
    let place: AppPlace
    let side: CGFloat

    var body: some View {
        if case let .game(kind) = place {
            PaeoniaBannerGameIcon(kind: kind)
                .frame(width: side, height: side)
        } else {
            Image(systemName: symbol)
                .font(.system(size: side * 0.55, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        }
    }

    private var symbol: String {
        switch place {
        case let .tab(tab): tab.systemImage
        case .game: "gamecontroller.fill"
        case .drawing: "pencil"
        case .chat: "bubble.left.fill"
        case .topic: "text.bubble.fill"
        case .memory: "photo.fill"
        case .round: "text.bubble.fill"
        case .todaysQuestion: "bubble.left.and.bubble.right.fill"
        case .call: "phone.fill"
        }
    }
}

extension PresencePlacePill.Content {
    /// The words a pill or the call's status line says.
    var title: String {
        switch self {
        case let .place(_, title): title
        case .withYou: String(localized: .presenceStatusWithYou)
        case .notInApp: String(localized: .presencePlaceNotInApp)
        }
    }
}
