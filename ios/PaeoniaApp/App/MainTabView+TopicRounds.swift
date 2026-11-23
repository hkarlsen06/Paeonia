import SwiftUI

/// Live topic rounds during a call (`Features/Topics/LiveRound`), over whatever screen is in front.
/// Together's "Talk about a topic" opens the picker (`PaeoniaDeepLink.topicRoundPicker`), and the
/// partner's callout opens their round (`PaeoniaDeepLink.topicRound`).
extension MainTabView {
    func presentingTopicRounds(on content: some View) -> some View {
        content.modifier(TopicRoundPresenter(coordinator: models.topicRounds, bannerCenter: bannerCenter))
    }

    func openTopicRound(_ deepLink: PaeoniaDeepLink) {
        switch deepLink {
        case .topicRoundPicker: models.topicRounds.showPicker()
        case let .topicRound(round): models.topicRounds.open(round)
        default: break
        }
    }
}

private struct TopicRoundPresenter: ViewModifier {
    let coordinator: TopicRoundCoordinator
    let bannerCenter: PaeoniaBannerCenter

    func body(content: Content) -> some View {
        content
            .sheet(item: sheet, onDismiss: coordinator.presentationEnded) { sheet in
                switch sheet {
                case .picker:
                    TopicRoundPicker(topics: coordinator.topics, onPick: coordinator.open)
                case let .consent(round):
                    PrivateTopicConsentSheet(
                        topicKey: round.topicKey,
                        topicName: coordinator.topics.topic(round.topicKey)?.title ?? "",
                        viewModel: coordinator.topics,
                        onConsented: { coordinator.open(round) }
                    )
                }
            }
            .fullScreenCover(item: roundModel, onDismiss: coordinator.presentationEnded) { model in
                TopicRoundScreen(model: model, onClose: coordinator.close, onPickAnotherTopic: coordinator.showPicker)
                    .environment(bannerCenter)
                    .paeoniaBanner(bannerCenter)
            }
            .onChange(of: coordinator.topics.hasPrivateTopicsConsent) { coordinator.closeWithoutConsent() }
    }

    private var sheet: Binding<TopicRoundSheet?> {
        Binding(
            get: { coordinator.sheet },
            set: { if $0 == nil, coordinator.sheet != nil { coordinator.dismissed() } }
        )
    }

    private var roundModel: Binding<TopicRoundModel?> {
        Binding(
            get: { coordinator.roundModel },
            set: { if $0 == nil, coordinator.roundModel != nil { coordinator.dismissed() } }
        )
    }
}
