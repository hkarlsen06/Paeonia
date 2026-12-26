#if DEBUG
  import SwiftUI

  /// "Just us" with a long history that loads a page at a time, slowly enough to scroll into
  /// the load. For checking the chat list: flinging up through older pages, keeping the reading
  /// position, the keyboard, and the long-press menu on rows of every length.
  nonisolated extension DeveloperScenario {
    static let chatHistory: [DeveloperScenario] = [chatLongHistory] + whoWrote + search

    static let chatLongHistory = DeveloperScenario(
      "chat-long-history", "Chat · a long history",
      "Three hundred messages over two weeks, forty at a time from a slow server", .localFlows
    ) { _ in DeveloperChatHistoryScreen() }
  }

  @MainActor
  enum DeveloperChatHistoryFixture {
    static let threadID = UUID(uuidString: "0b5e0000-0000-4000-8000-0000000000d0") ?? UUID()
    static let pageSize = 40

    private static let lines = [
      "Morning ☀️",
      "Did you sleep at all?",
      "I keep thinking about that little bakery by the harbour, the one with the blue door and the cardamom buns.",
      "Haha yes",
      "Can you pick up milk on the way home? And maybe something for dinner, I'm too tired to think about it.",
      "On the train now",
      "❤️",
      "That meeting went on forever. Two hours of slides about slides.",
      "Want to call later?",
      "Look at the sky right now",
      "Ok",
      "I found the photos from Bergen, the ones where it rained every single day and we didn't care at all.",
    ]

    /// Oldest first, every message from the same fixed clock so pages agree.
    static let messages: [ThreadChatMessage] = {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let count = 300
      let now = Date.now
      return (0..<count).map { index in
        // Runs of one to three messages per person, about an hour apart.
        let sender = (index / 2 + index / 5) % 2 == 0 ? robin : alex
        let createdAt = now.addingTimeInterval(-Double(count - index) * 67 * 60)
        return ThreadChatMessage(
          id: UUID(uuidString: String(format: "0b5e0000-0000-4000-8000-%012d", 1_000 + index)) ?? UUID(),
          threadID: threadID, subjectID: ThreadChatSubject.couple.id, senderUserID: sender,
          body: "\(lines[index % lines.count]) (\(index + 1))",
          createdAt: createdAt, clientOperationID: nil, delivery: .sent
        )
      }
    }()

    static var summary: ThreadChatSummary {
      let newest = messages[messages.count - 1]
      return ThreadChatSummary(
        threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: .couple,
        createdAt: messages[0].createdAt, updatedAt: newest.createdAt, lastMessageID: newest.id,
        lastMessageAt: newest.createdAt, lastMessageSenderUserID: newest.senderUserID,
        lastMessageBody: newest.body)
    }

    /// The page before `cursor`, or the newest page.
    static func page(before cursor: ThreadChatMessageCursor?) -> ThreadChatMessagePage {
      let end = cursor.flatMap { cursor in messages.firstIndex { $0.id == cursor.messageID } } ?? messages.count
      let start = max(0, end - pageSize)
      return ThreadChatMessagePage(messages: Array(messages[start..<end]), hasMore: start > 0)
    }

    /// The chat with its newest page on the phone and the rest on the slow server.
    static func makeViewModel() async -> ThreadChatViewModel {
      let cache = InMemoryThreadChatCache()
      let owner = DeveloperScenarioFixture.currentUserID
      await cache.saveSummaries([summary], ownerUserID: owner)
      await cache.saveMessages(
        page(before: nil).messages, ownerUserID: owner, subjectID: ThreadChatSubject.couple.id
      )
      let service = ThreadChatService(
        gateway: DeveloperChatHistoryGateway(), cache: cache,
        pendingOperationStore: InMemoryPendingSyncOperationRepository()
      )
      let model = ThreadChatViewModel(
        subject: .couple, coupleID: DeveloperScenarioFixture.coupleID,
        participants: DeveloperCallFixture.participants, service: service
      )
      await model.prepare()
      return model
    }
  }

  struct DeveloperChatHistoryScreen: View {
    @State private var viewModel: ThreadChatViewModel?

    var body: some View {
      NavigationStack {
        if let viewModel {
          ThreadChatView(viewModel: viewModel, participants: DeveloperCallFixture.participants)
        }
      }
      .task { viewModel = await DeveloperChatHistoryFixture.makeViewModel() }
    }
  }

  /// A server that takes 0.6 s for each page.
  private actor DeveloperChatHistoryGateway: ThreadChatGateway {
    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) async -> ThreadSummaryPage {
      guard cursor == nil else { return ThreadSummaryPage(changes: [], cursor: nil) }
      let summary = await DeveloperChatHistoryFixture.summary
      return ThreadSummaryPage(
        changes: [ThreadSummaryPage.Change(threadID: summary.threadID, summary: summary)],
        cursor: ThreadSummaryCursor(
          coupleID: summary.coupleID, updatedAt: summary.updatedAt, threadID: summary.threadID
        )
      )
    }

    func loadMessages(threadID _: UUID, subjectID _: UUID, before cursor: ThreadChatMessageCursor?) async
      -> ThreadChatMessagePage
    {
      if cursor != nil { try? await Task.sleep(for: .milliseconds(600)) }
      return await DeveloperChatHistoryFixture.page(before: cursor)
    }

    func createThreadWithMessage(
      _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
      throw ThreadChatServiceError.unavailable
    }

    func sendMessage(
      threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID],
      operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
      throw ThreadChatServiceError.unavailable
    }

    func setReaction(on _: ThreadChatItemID, emoji _: String?) {}
  }
#endif
