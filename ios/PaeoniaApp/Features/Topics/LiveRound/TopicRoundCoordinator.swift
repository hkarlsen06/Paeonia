import Foundation

/// The live topic rounds during a call: the topic picker, the yes a private topic needs first, and
/// the round screen. One shows at a time over the app. A new one waits until the one up has gone,
/// because SwiftUI can't present while a sheet or cover is still leaving. `MainTabView` presents
/// them (`TopicRoundPresenter`) and opens them from Together and from the partner's callout.
@Observable
final class TopicRoundCoordinator {
    enum Presentation {
        case picker
        /// A private topic asks for this person's yes before its round opens.
        case consent(TopicRound)
        case round(TopicRoundModel)
    }

    let topics: TopicsViewModel
    let dailyChallenge: DailyChallengeViewModel
    private(set) var presented: Presentation?
    /// Shows once `presented` has gone.
    @ObservationIgnored private var waiting: Presentation?

    init(topics: TopicsViewModel, dailyChallenge: DailyChallengeViewModel) {
        self.topics = topics
        self.dailyChallenge = dailyChallenge
    }

    var isPresenting: Bool {
        presented != nil
    }

    /// The picker or the question before a private topic, which show as a sheet.
    var sheet: TopicRoundSheet? {
        switch presented {
        case .picker: .picker
        case let .consent(round): .consent(round)
        case .round, nil: nil
        }
    }

    /// The round screen, which shows as a full-screen cover.
    var roundModel: TopicRoundModel? {
        if case let .round(model) = presented { model } else { nil }
    }

    /// The round on screen, which the call shares with the partner.
    var round: TopicRound? {
        if case let .round(model) = presented { model.round } else { nil }
    }

    func showPicker() {
        show(.picker)
    }

    /// Opens the round screen on `round`, after the yes a private topic needs. An open round screen
    /// moves to it.
    func open(_ round: TopicRound) {
        guard !topics.needsPrivateTopicsConsent(toOpen: round.topicKey) else {
            show(.consent(round))
            return
        }
        topics.open(round.topicKey)
        if case let .round(model) = presented {
            model.follow(round)
        } else {
            show(.round(TopicRoundModel(round: round, topics: topics, dailyChallenge: dailyChallenge)))
        }
    }

    /// Moves an open round screen to the partner's round. False when no round screen is open, or the
    /// round is in a private topic this person has not said yes to, which the callout then asks.
    func follow(_ round: TopicRound) -> Bool {
        guard case let .round(model) = presented, !topics.needsPrivateTopicsConsent(toOpen: round.topicKey)
        else { return false }
        topics.open(round.topicKey)
        model.follow(round)
        return true
    }

    /// Closes what is up, and drops what waited for it.
    func close() {
        waiting = nil
        presented = nil
    }

    /// A swipe or the system closed what was up. What waits for it still shows.
    func dismissed() {
        presented = nil
    }

    /// What was up has gone off screen, so what waits for it shows now.
    func presentationEnded() {
        guard presented == nil else { return }
        presented = waiting
        waiting = nil
    }

    /// What is up closes first, and the new one waits for it to go.
    private func show(_ presentation: Presentation) {
        guard presented != nil else {
            presented = presentation
            return
        }
        waiting = presentation
        presented = nil
    }

    /// A private round closes when the yes is taken back, here or on another phone.
    func closeWithoutConsent() {
        guard case let .round(model) = presented,
              topics.needsPrivateTopicsConsent(toOpen: model.topicKey)
        else { return }
        close()
    }
}

enum TopicRoundSheet: Hashable, Identifiable {
    case picker
    case consent(TopicRound)

    var id: Self {
        self
    }
}
