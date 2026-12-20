import SwiftUI

nonisolated enum GameConversationLoadState: Hashable {
    case loading, failed, offline, removed
}

/// Full detail of an expanded finished-result card.
struct GameConversationHeader: View {
    let result: GameConversationResult?
    let participants: DailyChallengeParticipants
    var loadState = GameConversationLoadState.loading
    var onRetry: () -> Void = {}

    /// Drawings and boards stay this wide, so a picture doesn't make the card tall
    /// to scroll past.
    static let pictureWidth: CGFloat = 200

    private var people: GameConversationPeople { GameConversationPeople(participants: participants) }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if let result {
                content(result)
            } else if loadState == .removed {
                Text(.gamesConversationUnavailable)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            } else if loadState != .loading {
                PaeoniaLoadFailureView(
                    failure: loadState == .offline ? .offline : .other,
                    offlineTitle: .gamesConversationOfflineTitle,
                    offlineMessage: .gamesConversationOfflineMessage,
                    failedMessage: .gamesConversationFailedMessage
                ) {
                    Button(action: onRetry) { Text(.commonTryAgain) }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("game.conversation.result")
    }

    @ViewBuilder
    private func content(_ result: GameConversationResult) -> some View {
        switch result {
        case .mindMeld(let game):
            mindMeld(game)
        case .drawAndGuess(let round, let guesses):
            GameConversationDrawing(
                assetID: round.drawingMediaAssetID, use: .drawAndGuess(roundID: round.id, drawerID: round.drawerUserID)
            )
            Text(verbatim: round.word).font(PaeoniaTypography.sectionTitle)
            Text(.gamesConversationGuesses(people.name(for: round.guesserUserID)))
                .font(PaeoniaTypography.caption)
            ForEach(Array(guesses.enumerated()), id: \.offset) { _, guess in
                Text(verbatim: guess).font(PaeoniaTypography.body)
            }
        case .piccante(let game):
            piccante(game)
        case .consensio(let round):
            consensio(round)
        case .guessMySpot(let round):
            GameConversationSpot(round: round, people: people)
        case .storyChain(let story):
            storyChain(story)
        case .exquisiteCorpse(let figure):
            creature(figure)
        case .board(let kind, let game):
            GameConversationBoard(kind: kind, game: game, people: people)
        }
    }

    private func piccante(_ game: RemotePiccanteGame) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if game.phase != .finished {
                Text(.piccanteChatUnseen).font(PaeoniaTypography.body).foregroundStyle(.paeoniaTextSecondary)
                if let url = URL(string: "paeonia://games/piccante") {
                    Link(destination: url) { Text(.piccanteHubOpen) }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                }
            }
            PiccanteBox(game: game, shownBites: game.bites.count, revealsChilis: game.phase == .finished, selected: nil,
                partnerSelected: nil, pendingTile: nil, player: { owner in
                    BoardGamePlayerInfo(
                        name: owner == participants.currentUserID
                            ? participants.currentDisplayName ?? people.name(for: owner) : participants.partnerName,
                        photoAssetID: owner == participants.currentUserID
                            ? participants.currentProfilePhotoAssetID : participants.partnerProfilePhotoAssetID,
                        style: people.style(for: owner))
                }, select: { _ in }, showsOwnChili: game.phase == .finished)
            if Set(game.chilis.map(\.tile)).count == 1 {
                Label {
                    Text(.piccanteSameOne)
                } icon: {
                    Image(systemName: "heart.fill")
                }
                .font(PaeoniaTypography.title)
                .foregroundStyle(Color.paeoniaCelebration)
            }
            PiccanteResultNotes(game: game, userID: participants.currentUserID, partnerName: participants.partnerName)
        }
    }

    private func creature(_ figure: RemoteExquisiteCorpseFigure) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            VStack(spacing: 0) {
                ForEach(figure.parts.sorted { $0.partIndex < $1.partIndex }) { part in
                    if let assetID = part.drawingMediaAssetID {
                        GameConversationDrawing(
                            assetID: assetID, use: .corpseDrawing(partID: part.id, drawerID: part.drawerUserID)
                        )
                    }
                }
            }
            if let name = figure.name {
                Text(verbatim: name).font(PaeoniaTypography.sectionTitle)
            }
            ExquisiteCorpseRevealCredits(
                parts: figure.parts.compactMap { part in
                    guard let kind = part.kind else { return nil }
                    return ExquisiteCorpseRevealContent.Part(
                        kind: kind, drawing: nil, drawerIsMe: part.drawerUserID == participants.currentUserID,
                        drawer: GamePlayer(name: people.name(for: part.drawerUserID)), idea: part.idea?.text
                    )
                })
        }
    }

    private func mindMeld(_ game: RemoteMindMeldHistoryGame) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            HStack {
                Text(.dailyChallengeChoiceYou).foregroundStyle(.paeoniaMe)
                Spacer()
                Text(verbatim: participants.partnerName).foregroundStyle(.paeoniaPartnerText)
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            WordTrailLayout {
                MindMeldTrailView(
                    pairs: game.rounds.map {
                        (
                            mine: $0.myWord, theirs: $0.partnerWord,
                            isMeld: $0.outcome == .match || $0.countedByUserID != nil,
                            isCounted: $0.countedByUserID != nil
                        )
                    }, style: .detail, rowSpacing: PaeoniaSpacing.space8)
                    .fixedSize()
                    .visualEffect { content, proxy in
                        let width = proxy.bounds(of: .named(WordTrailLayout.space))?.width
                        return content.scaleEffect(WordTrailLayout.scale(proxy.size, to: width), anchor: .top)
                    }
            }
            .coordinateSpace(.named(WordTrailLayout.space))
        }
    }

    @ViewBuilder
    private func consensio(_ round: RemoteConsensioRound) -> some View {
        Text(verbatim: round.subject).font(PaeoniaTypography.sectionTitle)
        if let spot = round.spot, let guess = round.guess {
            ConsensioScale(
                subject: round.subject, leftEnd: round.leftEnd, rightEnd: round.rightEnd,
                pins: [
                    .init(id: "spot", position: spot, style: people.style(for: round.placerUserID)),
                    .init(id: "guess", position: guess, style: people.style(for: round.guesserUserID)),
                ],
                thread: .init(from: guess, to: spot, progress: 1)
            )
            .accessibilityValue(
                Text(
                    .consensioRevealStageA11Y(
                        ConsensioScaleValue.string(spot, in: round), ConsensioScaleValue.string(guess, in: round))))
        }
    }

    private func storyChain(_ story: RemoteStoryChainStory) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if let title = story.title {
                Text(verbatim: title).font(PaeoniaTypography.sectionTitle)
            }
            if let opening = story.openingText {
                Text(verbatim: opening).foregroundStyle(.paeoniaTextSecondary)
            }
            ForEach(story.lines) { line in
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(verbatim: people.name(for: line.authorUserID))
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(
                            line.authorUserID == participants.currentUserID
                                ? Color.paeoniaMe : Color.paeoniaPartnerText
                        )
                    Text(verbatim: line.text).font(PaeoniaTypography.body)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The word trail shrinks as a whole. Give the table its scaled height on
/// the first measurement, before it positions the reply and the other messages.
private struct WordTrailLayout: Layout {
    static let space = "GameConversationHeader.trail"

    static func scale(_ natural: CGSize, to width: CGFloat?) -> CGFloat {
        guard let width, natural.width > 0 else { return 1 }
        return min(1, width / natural.width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let trail = subviews.first else { return .zero }
        let size = trail.sizeThatFits(.unspecified)
        let width = min(size.width, proposal.width ?? size.width)
        return CGSize(width: width, height: size.height * Self.scale(size, to: width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top, proposal: .unspecified)
    }
}

struct GameConversationPeople {
    let participants: DailyChallengeParticipants

    func name(for userID: UUID) -> String {
        userID == participants.currentUserID ? String(localized: .consensioRevealYou) : participants.partnerName
    }

    func style(for userID: UUID) -> BoardPieceStyle {
        let mine = userID == participants.currentUserID
        return BoardPieceStyle(
            color: mine ? .boardGameMine : .boardGamePartner,
            mark: nil,
            initial: BoardPieceStyle.initial(
                of: mine ? participants.currentDisplayName ?? name(for: userID) : participants.partnerName),
            owner: mine ? .one : .two
        )
    }
}
