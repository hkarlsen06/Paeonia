import Foundation
import Observation
#if DEBUG
import OSLog
#endif

/// Loads the couple's answered-question history for the earlier-days section of the
/// Questions tab. It keeps the last good content visible across a failed refresh, so a
/// blip never blanks the section. Chat previews and unread marks come from
/// `DailyChallengeViewModel`, which the rows read directly.
@Observable
final class DailyChallengeHistoryViewModel {
    enum ViewState: Equatable {
        case loading
        case content([DailyChallengeQuestion])
        case empty
        case failed(PaeoniaFailure)
    }

    enum Notice: Equatable {
        case loadFailed(PaeoniaFailure)
    }

    private let service: any DailyChallengeServicing
    /// Reads every day of one question from the server. Nil when the read fails.
    private let readRounds: (DailyChallengeQuestion) async -> [DailyChallengeQuestion]?
    let currentUserID: UUID?
    #if DEBUG
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "DailyChallengeHistory"
    )
    #endif

    private(set) var state: ViewState = .loading
    private(set) var notice: Notice?
    /// Numbers each `load()` call in the order it started.
    private var loadSequence = 0
    /// The number of the newest load that has written a result. A load that started
    /// earlier never writes after it, so a slow older read can't overwrite a newer one.
    private var lastAppliedLoad = 0

    init(
        service: any DailyChallengeServicing, currentUserID: UUID?,
        readRounds: @escaping (DailyChallengeQuestion) async -> [DailyChallengeQuestion]? = { _ in nil }
    ) {
        self.service = service
        self.currentUserID = currentUserID
        self.readRounds = readRounds
    }

    /// Whether a screen that appears should start a load: nothing has loaded yet, or the
    /// last first load failed. Content and an empty result stay as they are until a
    /// pull to refresh or a new day asks for a reload.
    var needsLoad: Bool {
        switch state {
        case .loading, .failed: true
        case .content, .empty: false
        }
    }

    /// The loaded rounds, in no particular order.
    var questions: [DailyChallengeQuestion] {
        guard case .content(let questions) = state else { return [] }
        return questions
    }

    /// Loads (or reloads) the history. The first load drives the loading → content /
    /// empty / failed state. A reload that fails while content is already on screen
    /// keeps that content and surfaces a recoverable banner instead of an error state.
    ///
    /// Loads can overlap (first load, pull to refresh, retry, a new day), so each one
    /// takes a number when it starts and only writes if no newer load has written
    /// already. A cancelled load writes nothing and leaves the state alone; the next
    /// load settles it.
    func load() async {
        guard let currentUserID else {
            state = .empty
            return
        }

        loadSequence += 1
        let loadNumber = loadSequence

        if !hasContent { state = .loading }

        do {
            let questions = try await service.loadHistory(currentUserID: currentUserID)
            guard loadNumber > lastAppliedLoad else { return }
            lastAppliedLoad = loadNumber
            state = questions.isEmpty ? .empty : .content(questions)
        } catch {
            guard !error.isCancellation else { return }
            guard loadNumber > lastAppliedLoad else { return }
            showLoadFailure(error)
        }
    }

    /// How many answers one visit asks about. The partner sees an answer as they give their own,
    /// so only the ones the user gave last can wait.
    private static let unopenedAnswerLimit = 5

    /// Asks whether the partner has opened the newest answers they had not opened when the history
    /// was read. The history isn't live, so without this a card could say for days that they
    /// haven't. Today's questions are live and don't need it.
    func refreshUnopenedAnswers() async {
        let unopened = questions.filter(\.waitsForPartnerToOpen)
            .sorted { $0.latestAnswerDate > $1.latestAnswerDate }
            .prefix(Self.unopenedAnswerLimit)
        for question in unopened {
            let rounds = await readRounds(question)
            guard !Task.isCancelled else { return }
            guard let openedAt = rounds?.first(where: { $0.id == question.id })?.ownAnswerSeenByPartnerAt,
                  case .content(var current) = state, let index = current.firstIndex(where: { $0.id == question.id })
            else { continue }
            current[index].ownAnswerSeenByPartnerAt = openedAt
            state = .content(current)
        }
    }

    func dismissNotice() {
        notice = nil
    }

    private var hasContent: Bool {
        if case .content = state { return true }
        return false
    }

    private func showLoadFailure(_ error: Error) {
        logFailure("Loading the question history failed", error)
        if hasContent {
            // Keep what's on screen; nudge the user with a recoverable banner.
            notice = .loadFailed(PaeoniaFailure(error))
        } else {
            state = .failed(PaeoniaFailure(error))
        }
    }

    private func logFailure(_ context: String, _ error: Error) {
        #if DEBUG
        logger.error("\(context, privacy: .public): \(error.logDescription)")
        #endif
    }
}

extension DailyChallengeHistoryViewModel.Notice {
    var banner: PaeoniaBannerContent {
        switch self {
        case .loadFailed(let failure):
            .error(
                title: String(localized: .dailyChallengeHistoryLoadFailedTitle),
                message: String(localized: failure.dailyHistoryMessage),
                timing: .forFailure(failure)
            )
        }
    }
}

extension PaeoniaFailure {
    /// Only a phone without a connection is told to check it.
    var dailyHistoryMessage: LocalizedStringResource {
        self == .offline ? .dailyChallengeHistoryLoadFailedMessage : .commonLoadFailedMessage
    }
}
