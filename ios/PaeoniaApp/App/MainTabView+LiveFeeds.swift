import SwiftUI

extension MainTab {
    /// The live feeds this tab needs while it is on screen.
    var liveFeedTopic: LiveFeedTopic? {
        switch self {
        case .us: .usTab
        case .questions: .questionsTab
        case .camera: nil
        case .games: .gamesTab
        case .memories: .memoriesTab
        }
    }
}

extension View {
    /// Tells `LiveFeedDemand` which tab is on screen, which games the partner
    /// plays, and whether the app knows where the partner is. The live feeds that
    /// serve other tabs stop after a short linger.
    func liveFeedDemand(
        visibleTab: MainTab, partnerGames: [GameKind], retainedGames: Set<GameKind> = []
    ) -> some View {
        modifier(
            LiveFeedDemandModifier(visibleTab: visibleTab, partnerGames: partnerGames, retainedGames: retainedGames)
        )
    }
}

private struct LiveFeedDemandModifier: ViewModifier {
    let visibleTab: MainTab
    let partnerGames: [GameKind]
    let retainedGames: Set<GameKind>

    private var partnerPlaceKnown: Bool {
        PartnerPlace.shared.sighting != .unknown
    }

    func body(content: Content) -> some View {
        content
            // `onAppear` and `onChange` both publish. The set is idempotent, and
            // `onAppear` repairs the demand if a cover made this view disappear.
            .onAppear(perform: publish)
            .onChange(of: visibleTab) { publish() }
            .onChange(of: partnerGames) { publish() }
            .onChange(of: retainedGames) { publish() }
            .onChange(of: partnerPlaceKnown) { publish() }
    }

    private func publish() {
        LiveFeedDemand.shared.hold(
            Set([visibleTab.liveFeedTopic].compactMap(\.self)).union(retainedGames.map(LiveFeedTopic.partnerInGame)), for: .visibleTab
        )
        var partnerTopics = Set(partnerGames.map(LiveFeedTopic.partnerInGame))
        if !partnerPlaceKnown {
            partnerTopics.insert(.partnerPlaceUnknown)
        }
        LiveFeedDemand.shared.hold(partnerTopics, for: .partnerPlace)
    }
}
