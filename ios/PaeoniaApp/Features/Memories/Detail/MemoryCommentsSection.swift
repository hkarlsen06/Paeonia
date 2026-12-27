import SwiftUI

/// The way into a memory's chat, under its photos: a card that shows the newest message, and
/// the chat itself, pushed on top of the memory. Either partner can write. The chat opens with
/// both partners' notes. A message push opens the chat at once
/// (`MemoriesViewModel.commentsRequestedMemoryID`).
struct MemoryCommentsSection: View {
    let record: MemoryRecord
    let viewModel: MemoriesViewModel

    @Environment(\.threadChatContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var chat: ThreadChatViewModel?
    @State private var isShowingChat = false
    /// Hides the tabs before the chat is pushed, where they share its bar, as `MemoriesScreen`
    /// does for the map.
    @State private var isOpeningChat = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var sharesBarWithTabs: Bool { horizontalSizeClass == .regular }
    private var memoryID: UUID { record.snapshot.memoryID }
    private var subject: ThreadChatSubject { .memory(memoryID) }

    var body: some View {
        Group {
            if context.isAvailable {
                row
            }
        }
        .toolbarVisibility(
            sharesBarWithTabs && (isOpeningChat || isShowingChat) ? .hidden : .automatic, for: .tabBar
        )
        .navigationDestination(isPresented: $isShowingChat) {
            if let chat {
                ThreadChatScreen(viewModel: chat)
                    .toolbarVisibility(sharesBarWithTabs ? .automatic : .hidden, for: .tabBar)
                    .analyticsScreen("memory_comments")
            }
        }
        .onChange(of: viewModel.commentsRequestedMemoryID, initial: true) { _, requested in
            guard requested == memoryID, context.isAvailable else { return }
            viewModel.commentsRequestedMemoryID = nil
            open()
        }
    }

    private var row: some View {
        Button(action: open) {
            PaeoniaCard(padding: 0, surface: isUnread ? .attention : .tile) { rowContent }
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityElement(children: .combine)
        .accessibilityValue(
            isUnread ? Text(.dailyChatCardUnreadTitle(context.participants.partnerName)) : Text(verbatim: "")
        )
    }

    private var rowContent: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .frame(width: PaeoniaSpacing.space24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(.memoriesCommentsTitle)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                previewText
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isUnread {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 8, height: 8)
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space12)
        .contentShape(Rectangle())
        // A message that arrives while the memory is open crossfades into the preview.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: previewLine)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isUnread)
    }

    private var isUnread: Bool {
        context.summaries?.isUnread(subject) ?? false
    }

    @ViewBuilder
    private var previewText: some View {
        if let line = previewLine, let summary, let text = summary.lastMessagePreview {
            AuthorLine(
                context.participants.author(isCurrentUser: isLastMessageOwn), Text(verbatim: text),
                spoken: line, textStyle: .caption1
            )
            .contentTransition(.opacity)
        } else {
            Text(.memoriesCommentsRowEmpty)
        }
    }

    private var summary: ThreadChatSummary? {
        context.summaries?.summary(for: subject)
    }

    private var isLastMessageOwn: Bool {
        summary?.lastMessageSenderUserID == context.participants.currentUserID
    }

    /// "Robin: Miss this day", for the newest message. The row shows the sender's avatar and
    /// VoiceOver reads the name.
    private var previewLine: String? {
        guard let text = summary?.lastMessagePreview else { return nil }
        let name = isLastMessageOwn
            ? String(localized: .memoriesCommentsRowYou)
            : context.participants.partnerName
        return String(localized: .memoriesCommentsRowPreview(name, text))
    }

    private func open() {
        guard !isShowingChat, !isOpeningChat else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningChat = true }
        Task {
            // Read before the push, so the chat's first frame already has its messages.
            chat = await context.makeViewModel(subject: subject, header: ThreadChatHeader(memory: record))
            isShowingChat = chat != nil
            isOpeningChat = false
        }
    }
}

extension ThreadChatHeader {
    /// The card at the top of a memory's chat: its first photo, title and date, then both
    /// partners' notes in the order the memory page shows them. A video is left out, since
    /// the card shows pictures only.
    init(memory record: MemoryRecord) {
        let snapshot = record.snapshot
        let own = snapshot.ownNote?.visibleBody.map { ThreadChatNote(isOwn: true, body: $0) }
        let partner = snapshot.partnerNote?.visibleBody.map { ThreadChatNote(isOwn: false, body: $0) }
        let photo = snapshot.media.filter { $0.isVisible && !$0.isVideo }.sortedForMemoryDisplay().first
        self.init(
            eyebrow: String(localized: .chatHeaderMemory),
            title: snapshot.title ?? "",
            detail: snapshot.displayDate.formatted(MemoryDateStyle.long),
            media: photo?.media, mediaContext: photo?.mediaContext ?? .init(.memory),
            notes: [own, partner].compactMap(\.self)
        )
    }
}
