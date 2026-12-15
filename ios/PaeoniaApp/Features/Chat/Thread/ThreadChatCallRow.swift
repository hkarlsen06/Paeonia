import SwiftUI

/// A call's row in the middle of "Just us": a quiet line for a missed, declined, unanswered or
/// plain finished call, and a centered card when the call left photos, games or a daily question.
/// It has no reply, edit, reaction or report actions. A reply to it quotes its title and time
/// (`ThreadChatReplyPreview.call`).
struct ThreadChatCallRow: View {
    nonisolated static let thumbnailSize: CGFloat = 58

    let message: ThreadChatMessage
    let isOwn: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.attachmentImageProvider) private var attachmentImageProvider
    @Environment(\.locale) private var locale

    private var call: ThreadChatCall? { message.call }
    private var isFromPartnerUnanswered: Bool { call?.outcome == .missed && !isOwn }
    /// Only a call the person missed stands out. One they declined is not news to them.
    private var isMissedFromPartner: Bool { isFromPartnerUnanswered && call?.marksUnread == true }

    var body: some View {
        if let call {
            Group {
                if call.hasCardContent {
                    card(for: call)
                } else {
                    quietRow(for: call)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space12)
            .accessibilityIdentifier("chat.callRow")
        }
    }

    private func quietRow(for call: ThreadChatCall) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            header(for: call, prominent: isMissedFromPartner)
            if isFromPartnerUnanswered {
                CallBackButton(video: call.isVideo)
            }
        }
    }

    private func card(for call: ThreadChatCall) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            header(for: call, prominent: true)

            if !call.photoMediaAssetIDs.isEmpty {
                photos(call.photoMediaAssetIDs, memoryID: call.memoryID)
            }

            if !call.games.isEmpty || call.dailyQuestion != nil {
                chips(games: call.games, question: call.dailyQuestion)
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space12)
        .frame(maxWidth: 320)
        .paeoniaCardSurface(
            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous),
            fill: .paeoniaSurfacePrimary
        )
        .accessibilityIdentifier("chat.callCard")
    }

    private func header(for call: ThreadChatCall, prominent: Bool) -> some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            Image(systemName: call.symbol(isFromCurrentUser: isOwn))
                .foregroundStyle(prominent ? Color.paeoniaOrnament : .paeoniaTextSecondary)
                .accessibilityHidden(true)
            Text(verbatim: call.title(isFromCurrentUser: isOwn))
                .foregroundStyle(prominent ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
            Text(verbatim: "·")
                .foregroundStyle(.paeoniaTextTertiary)
                .accessibilityHidden(true)
            Text(message.createdAt, format: .dateTime.hour().minute())
                .foregroundStyle(.paeoniaTextTertiary)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func photos(_ assetIDs: [UUID], memoryID: UUID?) -> some View {
        let shown = Array(assetIDs.prefix(3))
        let stack = HStack(spacing: shown.count > 1 ? -PaeoniaSpacing.space8 : 0) {
            ForEach(Array(shown.enumerated()), id: \.element) { index, assetID in
                MemoryMediaImageView(
                    media: .photo(assetID), context: .init(.memory),
                    provider: attachmentImageProvider ?? MemoryMediaImageProviderFactory.shared,
                    height: Self.thumbnailSize,
                    cornerRadius: PaeoniaRadius.radius12,
                    allowsViewing: false
                )
                .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
                .overlay {
                    RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                        .strokeBorder(.paeoniaSurfacePrimary, lineWidth: 2)
                }
                .rotationEffect(.degrees(thumbnailAngle(index: index, count: shown.count)))
                .zIndex(Double(index))
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, PaeoniaSpacing.space2)

        if let memoryID {
            Button {
                PaeoniaHaptics.selection()
                PaeoniaNotificationRouter.shared.route(.memory(memoryID: memoryID, showsComments: false))
            } label: {
                stack
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityLabel(Text(.callsCardOpenPhotos))
            .accessibilityIdentifier("chat.callCard.photos")
        } else {
            stack
                .accessibilityHidden(true)
        }
    }

    private func thumbnailAngle(index: Int, count: Int) -> Double {
        guard !reduceMotion, count > 1 else { return 0 }
        if count == 2 { return index == 0 ? -3 : 3 }
        return switch index {
        case 0: -4
        case 2: 4
        default: 0
        }
    }

    private func chips(games: [GameKind], question: ThreadChatCall.DailyQuestion?) -> some View {
        CallCardChipLayout(spacing: PaeoniaSpacing.space8, lineSpacing: PaeoniaSpacing.space12) {
            ForEach(games, id: \.self) { gameChip($0) }
            if let question { questionChip(question) }
        }
    }

    private func gameChip(_ game: GameKind) -> some View {
        Button {
            PaeoniaHaptics.selection()
            PaeoniaNotificationRouter.shared.route(.game(game))
        } label: {
            chipLabel(symbol: "gamecontroller.fill", text: Text(game.name))
                .paeoniaTapTarget()
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityLabel(Text(.callsCardOpenGame(String(localized: game.name))))
        .accessibilityIdentifier("chat.callCard.game.\(game.rawValue)")
    }

    private func questionChip(_ question: ThreadChatCall.DailyQuestion) -> some View {
        let prompt = question.shortPrompt(for: locale)
        return Button {
            PaeoniaHaptics.selection()
            let link: PaeoniaDeepLink = question.bothAnswered
                ? .dailyChat(questionID: question.questionID)
                : .dailyReveal(instanceID: question.instanceID, coupleDayID: nil)
            PaeoniaNotificationRouter.shared.route(link)
        } label: {
            chipLabel(
                symbol: "bubble.left.and.text.bubble.right.fill",
                text: Text(verbatim: prompt)
            )
            .paeoniaTapTarget()
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityLabel(Text(.callsCardOpenQuestion(prompt)))
        .accessibilityIdentifier("chat.callCard.question")
    }

    private func chipLabel(symbol: String, text: Text) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
        return HStack(spacing: PaeoniaSpacing.space4) {
            Image(systemName: symbol)
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)
            text
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .background(.paeoniaSurfaceSecondary, in: shape)
        .overlay {
            shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeHairline)
        }
    }
}

/// Centers chips across lines and caps each chip to the card's width so long prompts wrap cleanly.
private struct CallCardChipLayout: Layout {
    let spacing: CGFloat
    let lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = lines(in: maxWidth, subviews: subviews)
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        let width = lines.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for line in lines(in: bounds.width, subviews: subviews) {
            var x = bounds.minX + (bounds.width - line.width) / 2
            for item in line.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Item {
        let index: Int
        let size: CGSize
    }

    private struct Line {
        var items: [Item] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(in maxWidth: CGFloat, subviews: Subviews) -> [Line] {
        var result: [Line] = []
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(childProposal)
            if let last = result.indices.last,
               result[last].width + spacing + size.width <= maxWidth {
                result[last].items.append(Item(index: index, size: size))
                result[last].width += spacing + size.width
                result[last].height = max(result[last].height, size.height)
            } else {
                result.append(Line(items: [Item(index: index, size: size)], width: size.width, height: size.height))
            }
        }
        return result
    }
}
