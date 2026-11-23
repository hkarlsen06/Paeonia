import SwiftUI

/// The topics a live round can use during a call, from Together. Picking one opens the round on its
/// first question nobody has started. A topic with no such question left shows as done. A private
/// topic shows only after this person's yes (`TopicsViewModel.roundTopics`).
struct TopicRoundPicker: View {
    let topics: TopicsViewModel
    let onPick: (TopicRound) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                    Text(.topicsRoundPickerMessage)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    content
                }
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                .padding(.vertical, PaeoniaSpacing.space16)
                .paeoniaReadableWidth()
            }
            .paeoniaScreenBackground()
            .navigationTitle(Text(.topicsRoundPickerTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Label { Text(.commonClose) } icon: { Image(systemName: "xmark") }
                    }
                    .accessibilityIdentifier("topics.round.picker.close")
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: topics.roundTopics.map(\.id)) {
            // Each topic's questions say whether a round has a question left there.
            for topic in topics.roundTopics {
                topics.open(topic.id)
            }
        }
        .analyticsScreen("topic_round_picker")
    }

    @ViewBuilder
    private var content: some View {
        if !topics.hasLoadedOverview, let failure = topics.overviewFailure {
            PaeoniaLoadFailureView(failure: failure, offlineMessage: .topicsNoticeOfflineMessage) {
                Button {
                    Task { await topics.refreshOverview() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
        } else if !topics.hasLoadedOverview {
            ProgressView()
                .tint(.paeoniaAccentPrimary)
                .frame(maxWidth: .infinity)
        } else {
            TopicShelfGrid(
                topics: topics.roundTopics,
                newQuestionCount: { _ in 0 },
                onOpenTopic: pick,
                roundStart: topics.roundStart(in:)
            )
        }
    }

    private func pick(_ key: String) {
        guard case let .ready(round) = topics.roundStart(in: key) else { return }
        onPick(round)
    }
}
