import SwiftUI

/// Changes this device kept because a delivery was refused or never confirmed.
/// Removing one is permanent here and can't take back what already arrived.
struct EncryptionUnconfirmedSection: View {
    let review: EncryptionUnconfirmedReview
    @State private var expanded: EncryptionIdentity?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let snapshot = review.snapshot {
            let showing = expanded == snapshot.identity
            Section {
                toggle(snapshot, showing: showing)
                if showing {
                    Text(.encryptionUnconfirmedDetail)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .encryptionRowPadding()
                    ForEach(snapshot.items) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            EncryptionUnconfirmedRow(review: review, owner: snapshot.identity, item: item)
                            if let writing = item.writing {
                                Text(verbatim: writing)
                                    .font(PaeoniaTypography.body)
                                    .foregroundStyle(.paeoniaTextPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .privacySensitive()
                                    .padding(.horizontal, PaeoniaSpacing.space16)
                                    .padding(.bottom, PaeoniaSpacing.space12)
                                    .accessibilityIdentifier("encryption.unconfirmed.writing")
                            }
                        }
                    }
                }
            } header: {
                Text(.encryptionUnconfirmedHeader)
            }
        }
    }

    private func toggle(_ snapshot: EncryptionUnconfirmedReview.Snapshot, showing: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                expanded = showing ? nil : snapshot.identity
            }
        } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.paeoniaWarning)
                    .accessibilityHidden(true)
                Text(.encryptionUnconfirmedTitle(snapshot.items.count))
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .rotationEffect(.degrees(showing ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .encryptionRowPadding()
            .contentShape(Rectangle())
        }
        .accessibilityValue(
            Text(showing ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed)
        )
        .accessibilityIdentifier("encryption.settings.unconfirmed")
    }
}

private struct EncryptionUnconfirmedRow: View {
    let review: EncryptionUnconfirmedReview
    let owner: EncryptionIdentity
    let item: UnconfirmedDelivery

    @State private var confirming: UnconfirmedDelivery?

    private var title: LocalizedStringResource {
        switch item.kind {
        case .createChatThreadWithMessage, .sendThreadMessage, .declineCallWithReply:
            .encryptionUnconfirmedMessage
        case .postStory:
            .encryptionUnconfirmedStory
        case .submitDailyAnswer:
            .encryptionUnconfirmedAnswer
        case .createMemory, .updateMemory, .setMemoryPlace, .hideMemory, .upsertMemoryNote,
             .deleteMemoryNote, .attachMemoryMedia, .removeMemoryMedia:
            .encryptionUnconfirmedMemory
        case .saveCountdown, .deleteCountdown, .saveVisit, .deleteVisit, .saveTogetherItem,
             .setTogetherItemDone, .deleteTogetherItem:
            .encryptionUnconfirmedPlan
        case .pickDrawWord, .submitGameDrawing, .submitGameGuess, .giveUpGameRound, .reopenGameDrawing,
             .storyChainStartStory, .storyChainAddLine, .storyChainNameStory, .lockMindMeldWord,
             .piccanteChoose, .piccanteHide, .piccanteBite, .piccanteSniff, .piccanteRematch,
             .placeConsensioSpot, .guessConsensioSpot, .guessMySpotSend, .guessMySpotGuess,
             .guessMySpotDeleteRound, .exquisiteCorpseSubmitPart, .boardGameMove, .boardGameRematch:
            .encryptionUnconfirmedGame
        default:
            .encryptionUnconfirmedChange
        }
    }

    private var time: String {
        item.createdAt.formatted(.dateTime.day().month().year().hour().minute().second())
    }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(verbatim: time)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("encryption.unconfirmed.summary")
            Spacer(minLength: 0)
            if review.removing == item.id {
                ProgressView()
                    .accessibilityLabel(Text(.commonLoading))
            } else {
                removeButton
            }
        }
        .encryptionRowPadding()
        .alert(Text(.encryptionUnconfirmedConfirmTitle), isPresented: Binding(
            get: { confirming == item }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { selected in
            Button(role: .destructive) {
                Task { await review.remove(selected, for: owner) }
            } label: {
                Text(.encryptionUnconfirmedRemove)
            }
            .accessibilityIdentifier("encryption.unconfirmed.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
            .accessibilityIdentifier("encryption.unconfirmed.cancel")
        } message: { _ in
            Text(.encryptionUnconfirmedConfirmDetail(String(localized: title), time))
        }
    }

    private var removeButton: some View {
        Button(role: .destructive) {
            confirming = item
        } label: {
            Image(systemName: "trash")
                .foregroundStyle(.paeoniaDestructive)
                .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .disabled(review.removing != nil)
        .accessibilityLabel(Text(.encryptionUnconfirmedRemoveLabel(String(localized: title), time)))
        .accessibilityIdentifier("encryption.unconfirmed.remove")
    }
}
