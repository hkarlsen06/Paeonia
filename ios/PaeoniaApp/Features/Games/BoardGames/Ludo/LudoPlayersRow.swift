import SwiftUI

/// Ludo players. My avatar is on the leading side, my partner's on the trailing
/// side. Whoever's turn it is, or whoever won, gets a card in their piece color, a
/// ring in that color round their avatar and a bold name. Once a game ends, each name has the player's wins
/// under it, or the couple's games sit between the two. At accessibility text
/// sizes the row stacks.
struct LudoPlayersRow: View {
    let me: BoardGamePlayerInfo
    let partner: BoardGamePlayerInfo
    let turn: BoardGameTurnLabel
    let partnerName: String
    /// Nil in a replay, where the partner is neither here nor away.
    let partnerIsHere: Bool?
    var result: BoardGameResultContent?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.boardCountInResult) private var countInResult
    @Environment(\.showsBoardOwnerSymbols) private var showsOwnerSymbols
    @ScaledMetric(relativeTo: .caption) private var ownerSymbolSide: CGFloat = 10

    private static let avatarSize: CGFloat = 44
    private static let minimumColumnWidth: CGFloat = 88

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                stacked
            } else {
                sideBySide
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: turn)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: partnerIsHere)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: result == nil)
        .gamePartnerSounds(isHere: partnerIsHere ?? false)
    }

    // MARK: Layouts

    private var sideBySide: some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
            column(for: me, isMe: true)
                .boardGameFrame(.me)
            Spacer(minLength: 0)
            if let together {
                together
                    .padding(PaeoniaSpacing.space8)
                    .backdrop(color: .paeoniaBackgroundSecondary, isActive: false)
                Spacer(minLength: 0)
            }
            column(for: partner, isMe: false)
                .boardGameFrame(.partner)
        }
        .frame(maxWidth: .infinity)
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            row(for: me, isMe: true)
            row(for: partner, isMe: false)
            together
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var together: BoardGameTogetherCount? {
        guard !countInResult, let result, result.playStyle == .together else { return nil }
        return BoardGameTogetherCount(result: result, partnerName: partnerName)
    }

    /// Avatar over name.
    private func column(for player: BoardGamePlayerInfo, isMe: Bool) -> some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            avatar(for: player, isMe: isMe)
            styledName(isMe: isMe)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
            if isAway(isMe: isMe) { GamePartnerAwayLabel() }
            winCount(isMe: isMe)
        }
        .padding(PaeoniaSpacing.space8)
        .backdrop(color: player.style.color, isActive: isActive(isMe: isMe))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(isMe: isMe))
        .modifier(BoardPartnerControl(isPartner: !isMe, playerValue: spokenTurn(isMe: isMe)))
        .frame(minWidth: Self.minimumColumnWidth)
    }

    /// Avatar beside name, for accessibility text sizes.
    private func row(for player: BoardGamePlayerInfo, isMe: Bool) -> some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            avatar(for: player, isMe: isMe)
            VStack(alignment: .leading, spacing: 0) {
                styledName(isMe: isMe)
                if isAway(isMe: isMe) { GamePartnerAwayLabel() }
            }
            Spacer(minLength: 0)
            winCount(isMe: isMe)
        }
        .padding(PaeoniaSpacing.space8)
        .backdrop(color: player.style.color, isActive: isActive(isMe: isMe))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(isMe: isMe))
        .modifier(BoardPartnerControl(isPartner: !isMe, playerValue: spokenTurn(isMe: isMe)))
    }

    // MARK: Pieces

    private func avatar(for player: BoardGamePlayerInfo, isMe: Bool) -> some View {
        BoardGamePlayerAvatar(
            player: player,
            isActive: isActive(isMe: isMe),
            size: Self.avatarSize,
            isPartner: !isMe
        )
        .gamePartnerAway(isAway(isMe: isMe))
    }

    private func isAway(isMe: Bool) -> Bool {
        !isMe && partnerIsHere == false
    }

    @ViewBuilder
    private func winCount(isMe: Bool) -> some View {
        if let count = result?.winCount(isMe: isMe) {
            BoardGameResultCount(count: count)
                .transition(.opacity)
        }
    }

    private func isActive(isMe: Bool) -> Bool {
        turn.isActive(forMe: isMe)
    }

    private func name(isMe: Bool) -> Text {
        isMe ? Text(.boardGamesPlayerYou) : Text(verbatim: partnerName)
    }

    /// The name, bold and white while it is this player's turn or they won.
    private func styledName(isMe: Bool) -> some View {
        let active = isActive(isMe: isMe)
        return HStack(spacing: PaeoniaSpacing.space4) {
            if showsOwnerSymbols {
                BoardOwnerSymbol(owner: isMe ? me.style.owner : partner.style.owner)
                    .frame(width: ownerSymbolSide, height: ownerSymbolSide)
            }
            name(isMe: isMe)
                .font(PaeoniaTypography.caption.weight(active ? .bold : .regular))
        }
        .foregroundStyle(active ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
    }

    private func spokenName(isMe: Bool) -> Text {
        GamePlayersRow.spokenName(isMe: isMe, partnerName: partnerName, partnerIsHere: partnerIsHere)
    }

    /// "Your turn", "[Name]'s turn", "You won" or "[Name] won" for the active
    /// player, so VoiceOver hears what the colored card shows, then the wins once
    /// the game ends.
    private func spokenTurn(isMe: Bool) -> String {
        let turnLine = isActive(isMe: isMe) ? turn.spoken(partnerName: partnerName).map { String(localized: $0) } : nil
        let wins = result?.winCount(isMe: isMe).map { String(localized: .boardGamesScoreWins($0.after)) }
        return [turnLine, wins].compactMap { $0 }.joined(separator: ", ")
    }
}

private extension View {
    /// A tinted card hugging the avatar and name. It keeps them readable where a
    /// board runs under the row, as Ludo's does. Plum like a hub card's badge, and
    /// the player's piece color for the active player, mixed with plum so white text
    /// stays readable. No glass, because the system blurs glass again on every frame
    /// of the 3D board under it, which kept phones in a video call hot (2026-11-30).
    func backdrop(color: Color, isActive: Bool) -> some View {
        let tint = isActive
            ? color.mix(with: .paeoniaBackgroundSecondary, by: 0.45)
            : .paeoniaBackgroundSecondary
        return background(
            tint.paeoniaShade(.dense),
            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
        )
    }
}

#if DEBUG
#Preview("Turns") {
    VStack(spacing: PaeoniaSpacing.space24) {
        ForEach([BoardGameTurnLabel.yourTurn, .partnerTurn, .youWon, .partnerWon, .draw], id: \.self) { turn in
            LudoPlayersRow(
                me: BoardGamePreviewData.me,
                partner: BoardGamePreviewData.partner,
                turn: turn,
                partnerName: BoardGamePreviewData.partner.name,
                partnerIsHere: turn == .yourTurn
            )
        }
    }
    .contentMargins(for: .container, edges: .horizontal)
    .frame(maxHeight: .infinity)
    .background(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}

#Preview("Accessibility size") {
    LudoPlayersRow(
        me: BoardGamePreviewData.me,
        partner: BoardGamePreviewData.partner,
        turn: .partnerTurn,
        partnerName: BoardGamePreviewData.partner.name,
        partnerIsHere: true
    )
    .contentMargins(for: .container, edges: .horizontal)
    .frame(maxHeight: .infinity)
    .background(.paeoniaBackgroundSecondary)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.dark)
}
#endif
