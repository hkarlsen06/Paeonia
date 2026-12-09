import SwiftUI

extension DailyChallengeScreen {
    var tabContent: QuestionsTabContent {
        // Today's question has its own place above the list (`todaySlot`), so its chat
        // isn't listed again.
        let todayQuestionID = viewModel.snapshot.todayQuestion?.questionID
        let current = viewModel.snapshot.questions.filter {
            ($0.hasOwnAnswer || viewModel.isSending($0.id) || $0.isAwaitingCurrentUserAnswer)
                && $0.questionID != todayQuestionID
        }
        return QuestionsTabContent(
            current: current,
            topics: topicsCard?.waitingQuestions ?? [],
            history: (historyViewModel?.questions ?? []).filter { $0.questionID != todayQuestionID },
            conversations: ordinaryConversations,
            messageDate: { viewModel.threadSummary(for: $0.questionID)?.lastMessageAt },
            isNew: { viewModel.attentionDate(for: $0) != nil }
        )
    }

    @ViewBuilder
    func waitingSection(_ content: QuestionsTabContent) -> some View {
        let waitingRows = content.waitingForYou
        if !waitingRows.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                Text(.chatsWaitingForYou)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                // A few rows, so no lazy stack. A lazy one fading out with the section
                // draws the recent list's first row in its place.
                ForEach(waitingRows) { todayRow($0) }
            }
        }
    }

    @ViewBuilder
    func conversationSection(_ content: QuestionsTabContent) -> some View {
        let recent = content.recent
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                Text(.chatsRecentConversations)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                // Built up front, a page at a time (`onScrollNearEnd`). The rows differ in height.
                VStack(spacing: PaeoniaSpacing.space12) {
                    ForEach(recent.prefix(recentLimit.count)) { todayRow($0) }
                }
                // Without the group, a section that glides moves its rows twice, so they start
                // a section's height out of place.
                .geometryGroup()
            }
        }
    }
}

struct ChatsSectionLayout: Equatable {
    enum HistoryStatus: Equatable {
        case loading
        case failed
        case done

        init(_ state: DailyChallengeHistoryViewModel.ViewState) {
            switch state {
            case .loading: self = .loading
            case .failed: self = .failed
            case .empty, .content: self = .done
            }
        }
    }

    let isDayComplete: Bool
    let isCalm: Bool
    let waiting: [UUID]
    let recent: [UUID]
    let quietGames: [GameKind]
    let history: HistoryStatus?
}
