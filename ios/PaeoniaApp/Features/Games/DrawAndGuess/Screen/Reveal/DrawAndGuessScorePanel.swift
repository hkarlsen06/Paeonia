import SwiftUI

/// The points of a solved round, for the guesser and for the drawer, in one
/// short row: the avatars, each total and the points it just gained. "Together"
/// shows the couple's total. "Against each other" shows one total for each
/// partner, with no winner banner. VoiceOver reads the totals with the names.
struct DrawAndGuessScorePanel: View {
    let score: DrawAndGuessRevealScore
    let me: GamePlayer
    let partner: GamePlayer
    let isCounting: Bool
    /// How far the totals have counted, from 0 to 1. The reveal's score ticks move it.
    let countProgress: Double
    let animates: Bool
    /// The result's last try failed for lack of a connection. Only then does the panel say
    /// the score updates once online, so a result on its normal way never flashes that line.
    let isHeldOffline: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            totals
            if score.isEstimate, isHeldOffline {
                Text(.gamesDrawAndGuessRevealOfflineScore)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaSyncPending)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spokenSummary))
        .accessibilityIdentifier("draw.reveal.score")
    }

    @ViewBuilder
    private var totals: some View {
        switch score.style {
        case let .together(column):
            HStack(spacing: PaeoniaSpacing.space12) {
                HStack(spacing: PaeoniaSpacing.space4) {
                    GameAvatar(player: me, isMe: true, size: 32)
                    PaeoniaHeartDivider(width: 40)
                    GameAvatar(player: partner, isMe: false, size: 32)
                }
                total(column)
            }
        case let .against(mine, theirs):
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
                : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space32))
            layout {
                HStack(spacing: PaeoniaSpacing.space8) {
                    GameAvatar(player: me, isMe: true, size: 32)
                    total(mine)
                }
                HStack(spacing: PaeoniaSpacing.space8) {
                    GameAvatar(player: partner, isMe: false, size: 32)
                    total(theirs)
                }
            }
        }
    }

    /// "12 +3".
    private func total(_ column: DrawAndGuessRevealScore.Column) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space4) {
            DrawAndGuessSteppedNumber(
                from: column.before,
                to: column.after,
                progress: countProgress,
                animates: animates
            )
            .font(PaeoniaTypography.title)
            .foregroundStyle(.paeoniaTextPrimary)
            DrawAndGuessAddedPoints(points: column.added, isShown: isCounting, animates: animates)
                .font(PaeoniaTypography.bodyEmphasis)
        }
    }

    private var spokenSummary: LocalizedStringResource {
        switch score.style {
        case let .together(column):
            .gamesDrawAndGuessScoreTogetherA11Y(String(localized: .gamesDrawAndGuessPoints(column.after)))
        case let .against(mine, theirs):
            .gamesDrawAndGuessScoreAgainstA11Y(
                String(localized: .gamesDrawAndGuessPoints(mine.after)),
                partner.name,
                String(localized: .gamesDrawAndGuessPoints(theirs.after))
            )
        }
    }
}

/// A total that counts from the old number to the new one in steps, one for
/// each score tick of the reveal, so every tick moves the number. A total the
/// server changes later shows at once.
private struct DrawAndGuessSteppedNumber: View {
    let from: Int
    let to: Int
    let progress: Double
    let animates: Bool

    private var shown: Int {
        from + Int((Double(to - from) * min(max(progress, 0), 1)).rounded())
    }

    var body: some View {
        Text(verbatim: "\(shown)")
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .animation(animates ? PaeoniaMotion.buttonPress : nil, value: shown)
    }
}

/// A total that counts from the old number to the new one.
struct DrawAndGuessCountingNumber: View {
    let to: Int
    let isCounting: Bool
    let animates: Bool
    @State private var shown: Int

    init(from: Int, to: Int, isCounting: Bool, animates: Bool) {
        self.to = to
        self.isCounting = isCounting
        self.animates = animates
        _shown = State(initialValue: isCounting && !animates ? to : from)
    }

    var body: some View {
        Text(verbatim: "\(shown)")
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .onChange(of: isCounting, initial: true) { _, counting in
                guard counting else { return }
                if animates {
                    withAnimation(.linear(duration: 0.6)) { shown = to }
                } else {
                    shown = to
                }
            }
            // The server's total replaces the one this phone guessed, without counting again.
            .onChange(of: to) { _, newTotal in
                if isCounting { shown = newTotal }
            }
    }
}

/// "+3" next to a total. It pops in when the count starts.
struct DrawAndGuessAddedPoints: View {
    let points: Int
    let isShown: Bool
    let animates: Bool

    var body: some View {
        Text(verbatim: "+\(points)")
            .monospacedDigit()
            .foregroundStyle(.paeoniaAccentPrimary)
            .opacity(isShown ? 1 : 0)
            .scaleEffect(isShown || !animates ? 1 : 0.5, anchor: .leading)
            .animation(animates ? PaeoniaMotion.cardReveal : nil, value: isShown)
    }
}
