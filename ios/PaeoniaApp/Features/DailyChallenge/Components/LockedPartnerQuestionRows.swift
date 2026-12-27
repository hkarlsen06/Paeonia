import SwiftUI

extension DailyFlowZoom {
    /// The zoom source of a locked row on the Home card. It differs from the question
    /// id, which the Questions tab list uses, so the two tabs never share a source.
    static func homePartnerQuestion(_ id: UUID) -> String {
        "dailyFlow.us.partnerQuestion.\(id.uuidString)"
    }
}

/// Questions from earlier days that the partner answered and the user has not, shown
/// inside a daily question card as locked rows: Robin answered "**A memory that
/// stayed**", and "Yesterday" below it. A row shows only the question's short prompt, never the
/// partner's answer, and opens that question's answer flow.
struct LockedPartnerQuestionRows: View {
    let state: DailyChallengeCardState
    let partnerName: String
    let partnerPhotoAssetID: UUID?
    /// Set on Home so a tapped row is the source its answer flow zooms out of.
    var zoomNamespace: Namespace.ID?
    var onOpen: (UUID) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !state.lockedPartnerQuestions.isEmpty {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                ForEach(state.lockedPartnerQuestions) { question in
                    row(question)
                }

                if state.moreLockedPartnerQuestionCount > 0 {
                    Text(.dailyChallengeLockedMore(state.moreLockedPartnerQuestionCount))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .padding(.horizontal, PaeoniaSpacing.space4)
                }
            }
        }
    }

    private func row(_ question: DailyChallengeCardState.LockedPartnerQuestion) -> some View {
        Button { onOpen(question.id) } label: {
            rowContent(question)
        }
        .buttonStyle(.paeoniaPressableRow)
        .zoomSource(DailyFlowZoom.homePartnerQuestion(question.id), in: zoomNamespace)
        .accessibilityLabel(Text(.dailyChallengeLockedA11YReady(partnerName, question.shortPrompt)))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("daily.lockedRow")
    }

    private func rowContent(_ question: DailyChallengeCardState.LockedPartnerQuestion) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            HStack {
                lockedAvatar
                if dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: PaeoniaSpacing.space12)
                    disclosure
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(rowText(question))
                    .foregroundStyle(.paeoniaTextPrimary)
                if let day = Self.dayText(daysAgo: question.daysAgo) {
                    Text(verbatim: day)
                        .foregroundStyle(.paeoniaTextTertiary)
                }
            }
            .font(PaeoniaTypography.caption)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            if !dynamicTypeSize.isAccessibilitySize {
                disclosure
            }
        }
        .padding(PaeoniaSpacing.space12)
        .background(.paeoniaBackgroundPrimary, in: Self.rowShape)
        .overlay { Self.rowShape.strokeBorder(Self.tone.edge, lineWidth: Self.tone.edgeWidth) }
        .contentShape(Rectangle())
    }

    private var disclosure: some View {
        Image(systemName: "chevron.right")
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityHidden(true)
    }

    /// The row's sentence with the question's short prompt in bold.
    private func rowText(_ question: DailyChallengeCardState.LockedPartnerQuestion) -> AttributedString {
        var text = AttributedString(localized: .dailyChallengeLockedRow(partnerName, question.shortPrompt))
        // Search from the end so a partner name that contains the prompt stays plain.
        if let range = text.range(of: question.shortPrompt, options: .backwards) {
            text[range].inlinePresentationIntent = .stronglyEmphasized
        }
        return text
    }

    /// The day the question is from, on its own line, such as "Yesterday".
    private static func dayText(daysAgo: Int) -> String? {
        switch daysAgo {
        case ...0: nil
        case 1: String(localized: .dailyChallengeLockedYesterday)
        default: String(localized: .dailyChallengeLockedDaysAgo(daysAgo))
        }
    }

    /// The partner's avatar with a small lock on its bottom-right edge: they answered,
    /// and the answer opens once the user answers too.
    private var lockedAvatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: partnerPhotoAssetID,
            name: partnerName,
            tint: .paeoniaPartner,
            size: Self.avatarSize,
            isCurrentUser: false
        )
        .overlay(alignment: .bottomTrailing) {
            Image(systemName: "lock.fill")
                .font(.system(size: Self.lockSize * 0.55, weight: .bold))
                .foregroundStyle(.paeoniaTextInverse)
                .frame(width: Self.lockSize, height: Self.lockSize)
                .background(Color.paeoniaPartnerWaiting, in: Circle())
                // A ring in the row's color keeps the badge apart from the photo.
                .overlay(Circle().strokeBorder(.paeoniaBackgroundPrimary, lineWidth: 1.5))
                .offset(x: 3, y: 3)
        }
        .accessibilityHidden(true)
    }

    private static let rowShape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
    private static let tone = PaeoniaTileTone.partnerWaiting
    private static let avatarSize: CGFloat = 32
    private static let lockSize: CGFloat = 16
}

#if DEBUG
#Preview("Locked rows") {
    let questions = [
        DailyChallengeCardState.LockedPartnerQuestion(id: UUID(), shortPrompt: "A memory that stayed"),
        DailyChallengeCardState.LockedPartnerQuestion(id: UUID(), shortPrompt: "Something small you love", daysAgo: 1),
    ]
    return VStack(spacing: PaeoniaSpacing.space24) {
        lockedRowsPreview(questions: questions, moreCount: 3)
        lockedRowsPreview(questions: questions, moreCount: 0)
    }
    .padding(.vertical, PaeoniaSpacing.space20)
    .contentMargins(for: .container, edges: .horizontal)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}

private func lockedRowsPreview(
    questions: [DailyChallengeCardState.LockedPartnerQuestion],
    moreCount: Int
) -> some View {
    LockedPartnerQuestionRows(
        state: DailyChallengeCardState(
            kind: .complete,
            hasEarlierQuestionsToAnswer: true,
            lockedPartnerQuestions: questions,
            moreLockedPartnerQuestionCount: moreCount
        ),
        partnerName: "Oda",
        partnerPhotoAssetID: nil
    )
}
#endif
