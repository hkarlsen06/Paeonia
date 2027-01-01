import SwiftUI

/// A live round of a topic during a call. Both partners answer the same question without seeing the
/// other's answer, and both cards turn over together once both answers are in. Next question moves
/// both phones on. Close ends the round on this phone only. When the call ends the screen keeps
/// working, and only stops moving the partner's screen.
struct TopicRoundScreen: View {
    @Bindable var model: TopicRoundModel
    let onClose: () -> Void
    let onPickAnotherTopic: () -> Void

    @FocusState private var isComposerFocused: Bool
    @State private var roundScrolls = false
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(PartnerPresenceModel.self) private var presence: PartnerPresenceModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                TopicRoundHeader(model: model, onClose: close)
                    // Container margins on the header itself would leave no room for the title's second line.
                    .paeoniaReadableWidth(in: proxy, maxWidth: .infinity)
                    .partnerOverlayRegion(.avoid)
                content
            }
        }
        .paeoniaReadableWidth()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .closesOnSwipeRight(perform: close)
        .background { PaeoniaGlowBackground() }
        // The topic is followed live, so the partner's answer turns the cards over.
        .task(id: model.topicKey) { model.topics.open(model.topicKey) }
        .onChange(of: model.phase) { old, new in
            if new.isRevealed, !old.isRevealed { model.revealed() }
        }
        // Also a question that was already turned over when the screen opened, or turned over behind the
        // App Lock's cover.
        .onChange(of: model.revealedQuestionID, initial: true) { model.markRevealedSeen() }
        .onChange(of: model.dailyChallenge.notice) { _, notice in showBanner(for: notice) }
        .analyticsScreen("topic_round")
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .finished:
            TopicRoundFinishedView(topic: model.topic, onPickAnotherTopic: onPickAnotherTopic)
                .transition(.opacity)
        case .question:
            if let question = model.question {
                questionContent(question)
                    // A fresh card pair per question, so the next one starts face down without turning.
                    .id(question.id)
                    .transition(.opacity)
            } else if let failure = model.loadFailure {
                PaeoniaScreenScroll {
                    PaeoniaLoadFailureView(failure: failure, offlineMessage: .topicsNoticeOfflineMessage) {
                        Button {
                            model.topics.retry(model.topicKey)
                        } label: {
                            Text(.commonTryAgain)
                        }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                    }
                }
                .contentMargins(for: .container, edges: .horizontal)
            } else {
                PaeoniaLoadingState {
                    ProgressView().tint(.paeoniaAccentPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// The players at the top, where the answers turn over. The question sits low, right over the
    /// options and Lock in, so the thumb reaches what it reads. A long question or the keyboard scrolls.
    private func questionContent(_ question: DailyChallengeQuestion) -> some View {
        // Read the answers with their question. During a crossfade the old
        // geometry reader can still lay out after the model has moved on.
        let page = stack(question)
        let phase = model.phase
        return GeometryReader { screen in
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let height = proxy.size.height
                    ScrollView {
                        page
                            .paeoniaReadableWidth(in: proxy, maxWidth: .infinity)
                            .padding(.vertical, PaeoniaSpacing.space16)
                            .frame(minHeight: height, alignment: .top)
                            // The stack already fills the available height. Counting the scroll
                            // view's bottom inset again when Lock in disappears hides the call.
                            .onGeometryChange(for: Bool.self) { $0.size.height > height + 1 } action: {
                                roundScrolls = $0
                            }
                            .environment(\.partnerOverlayContentScrolls, roundScrolls)
                            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: phase)
                    }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .partnerOverlayRegion(.avoid, isActive: roundScrolls)
                    .scrollDismissesKeyboard(.interactively)
                }
                bottomBar(in: screen)
                    .partnerOverlayRegion(.controls)
            }
        }
        .partnerOverlayRegion(.writing)
    }

    /// The players and the reveal's headline, then the question and the options at the bottom.
    private func stack(_ question: DailyChallengeQuestion) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
            players(question)
                // The cards keep their own height instead of filling the room above the question.
                .fixedSize(horizontal: false, vertical: true)
                .partnerOverlayRegion(.avoid)
            if let headline = model.revealHeadline {
                Text(verbatim: headline)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(
                        model.phase == .revealed(.same) ? Color.paeoniaSuccess : .paeoniaTextPrimary
                    )
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .partnerOverlayRegion(.avoid)
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
            Spacer(minLength: PaeoniaSpacing.space24).frame(maxWidth: .infinity)
                .partnerOverlayRegion(.openSpace)
            Text(verbatim: question.prompt)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .partnerOverlayRegion(.avoid)
            if model.phase == .answering, let composer = model.composer {
                TopicRoundComposerView(
                    model: model, composer: composer, question: question, isFocused: $isComposerFocused
                )
                .partnerOverlayRegion(.avoid)
                .transition(.opacity)
            }
        }
    }

    private func players(_ question: DailyChallengeQuestion) -> some View {
        let participants = model.participants
        let tone: TopicRoundPlayerCard.Tone = model.phase == .revealed(.same) ? .match : .plain
        let partnerStatus = TopicRoundPartnerStatus(
            hasAnswered: question.hasPartnerAnswer, partner: presence?.partner, topicKey: model.topicKey)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space16))
        return layout {
            TopicRoundPlayerCard(
                person: participants.currentUserID.flatMap(participants.option(for:)),
                name: String(localized: .dailyChallengeChoiceYou),
                status: model.phase == .answering ? .topicsRoundStatusYourTurn : .topicsRoundStatusLockedIn,
                isLockedIn: model.phase != .answering,
                answer: model.ownAnswer,
                tone: tone
            )
            .accessibilityIdentifier("topics.round.card.own")
            TopicRoundPlayerCard(
                person: participants.partnerUserID.flatMap(participants.option(for:)),
                name: participants.partnerName,
                status: partnerStatus.text,
                isLockedIn: partnerStatus == .lockedIn,
                isAbsent: partnerStatus == .notHereYet,
                answer: model.partnerAnswer,
                tone: tone
            )
            .accessibilityIdentifier("topics.round.card.partner")
        }
        .paeoniaMarginOffset()
    }

    /// Takes its margins from the screen. With `.contentMargins(for: .container)` the system measures the height
    /// without them, so a button that wraps only inside the margins ran off the bottom of the screen.
    private func bottomBar(in screen: GeometryProxy) -> some View {
        Group {
            switch model.phase {
            case .answering:
                Button {
                    isComposerFocused = false
                    Task { await model.lockIn() }
                } label: {
                    Text(.topicsRoundLockIn)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .paeoniaMarginOffset()
                .disabled(!model.canLockIn)
                .accessibilityIdentifier("topics.round.lockIn")
            case .lockedIn:
                if model.isHeldOnPhone {
                    Text(.topicsRoundHeldOnPhone)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
            case .revealed:
                Button {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { model.next() }
                } label: {
                    Text(.topicsRoundNext)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .paeoniaMarginOffset()
                .accessibilityIdentifier("topics.round.next")
            }
        }
        .paeoniaReadableWidth(in: screen, maxWidth: .infinity)
        .padding(.vertical, PaeoniaSpacing.space12)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.phase)
    }

    private func close() {
        isComposerFocused = false
        onClose()
    }

    private func showBanner(for notice: DailyChallengeViewModel.Notice?) {
        guard let notice else { return }
        bannerCenter.show(notice.banner, for: .partnerContent)
        model.dailyChallenge.dismissNotice()
    }
}

/// The topic small at the top, the match count once a pick was revealed, and Close.
private struct TopicRoundHeader: View {
    let model: TopicRoundModel
    let onClose: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if !dynamicTypeSize.isAccessibilitySize {
                TopicArtwork(topicKey: model.topicKey, height: 36, playsBeat: false)
                    .frame(width: 44, height: 44)
            }
            // The count sits under the title, so it never cuts the topic's name short.
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                if let topic = model.topic {
                    Text(topic.title)
                        .font(PaeoniaTypography.collectionTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                if model.showsMatchCount {
                    Text(.topicsRoundMatches(model.matches))
                        .font(PaeoniaTypography.caption.weight(.bold))
                        .foregroundStyle(Color.paeoniaSuccess)
                        .paeoniaRollingNumber(Double(model.matches))
                        .transition(.opacity)
                        .accessibilityIdentifier("topics.round.matches")
                }
            }
            Spacer(minLength: PaeoniaSpacing.space8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
            }
            .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
            .accessibilityLabel(Text(.commonClose))
            .accessibilityIdentifier("topics.round.close")
        }
        .padding(.top, PaeoniaSpacing.space8)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: model.showsMatchCount)
    }
}

/// No question nobody has started is left in the topic for a round.
private struct TopicRoundFinishedView: View {
    let topic: TopicSummary?
    let onPickAnotherTopic: () -> Void

    var body: some View {
        PaeoniaScreenScroll {
            VStack(spacing: PaeoniaSpacing.space16) {
                if let topic {
                    TopicArtwork(topicKey: topic.id, height: 120)
                    Text(.topicsRoundFinishedTitle(topic.title))
                        .font(PaeoniaTypography.collectionHeroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(.topicsRoundFinishedMessage)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                Button(action: onPickAnotherTopic) {
                    Text(.topicsRoundFinishedPickAnother)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .padding(.top, PaeoniaSpacing.space8)
                .accessibilityIdentifier("topics.round.pickAnother")
            }
            .padding(.horizontal, PaeoniaSpacing.space32)
            .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        }
    }
}
