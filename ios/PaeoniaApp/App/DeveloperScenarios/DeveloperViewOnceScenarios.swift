#if DEBUG
  import SwiftUI
  import UIKit

  /// View-once photos and videos in "Just us" (`docs/features/view-once.md`), with bundled photos and
  /// no server. Opening Robin's photo in `chat-view-once` runs the real viewer and send queue,
  /// which stays on this phone.
  nonisolated extension DeveloperScenario {
    static let viewOnce: [DeveloperScenario] = [viewOnceChat, viewOnceViewer, viewOnceComposer]

    static let viewOnceChat = DeveloperScenario(
      "chat-view-once", "Chat · view-once photos and videos",
      "Robin's unopened photo, yours waiting, opened ones with a screenshot, one never opened, and two kept",
      .localFlows
    ) { _ in DeveloperViewOnceChatScreen() }

    static let viewOnceViewer = DeveloperScenario(
      "chat-view-once-viewer", "Chat · opening a view-once photo",
      "Robin's photo open full screen, with Save to chat", .localFlows
    ) { _ in DeveloperViewOnceViewerScreen() }

    static let viewOnceComposer = DeveloperScenario(
      "chat-view-once-composer", "Chat · sending a photo to view once",
      "The camera's editor opened from Just us, over a photo, with Send to Robin", .localFlows
    ) { _ in DeveloperViewOnceComposerScreen() }
  }

  /// The messages and photos the view-once scenarios show.
  @MainActor
  enum DeveloperViewOnceFixture {
    static let threadID = UUID(uuidString: "0b5e0000-0000-4000-8000-0000000000c0") ?? UUID()

    static func photo(_ name: String) -> ThreadChatAttachment? {
      guard let url = Bundle.main.url(forResource: "scenario-memory-\(name)", withExtension: "jpg"),
            let data = try? Data(contentsOf: url), let image = UIImage(data: data)
      else { return nil }
      return ThreadChatAttachment(
        kind: .photo, local: .bytes(data), width: Int(image.size.width), height: Int(image.size.height)
      )
    }

    /// Made once, so every read of the chat agrees on the times.
    static let messages: [ThreadChatMessage] = {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let video = ThreadChatAttachment(kind: .video, width: 1_080, height: 1_920, durationMs: 6_000)
      return [
        message(1, from: robin, minutesAgo: 3 * 24 * 60, viewOnce: .expired),
        message(2, from: alex, minutesAgo: 26 * 60, attachment: photo("oslo-cafe"), savedBy: robin),
        message(3, from: robin, minutesAgo: 25 * 60, body: "Haha, keep that one"),
        message(4, from: alex, minutesAgo: 5 * 60, attachment: video, viewOnce: .opened, screenshot: true),
        message(5, from: robin, minutesAgo: 4 * 60, viewOnce: .opened, screenshot: true),
        message(6, from: robin, minutesAgo: 3 * 60, attachment: photo("oslo-frogner"), savedBy: alex),
        message(7, from: alex, minutesAgo: 40, attachment: photo("oslo-opera"), viewOnce: .unopened),
        message(8, from: robin, minutesAgo: 6, body: "Look what I found"),
        message(9, from: robin, minutesAgo: 5, attachment: photo("bergen-bryggen"), viewOnce: .unopened),
      ]
    }()

    private static func message(
      _ index: Int, from sender: UUID, minutesAgo: Double, body: String = "",
      attachment: ThreadChatAttachment? = nil, viewOnce: ThreadChatViewOnce? = nil,
      savedBy: UUID? = nil, screenshot: Bool = false
    ) -> ThreadChatMessage {
      let createdAt = Date.now.addingTimeInterval(-minutesAgo * 60)
      return ThreadChatMessage(
        id: UUID(uuidString: String(format: "0b5e0000-0000-4000-8000-%012d", index)) ?? UUID(),
        threadID: threadID, subjectID: ThreadChatSubject.couple.id, senderUserID: sender, body: body,
        createdAt: createdAt, clientOperationID: nil, delivery: .sent,
        // An opened or expired one comes from the server without its photo or video.
        attachments: viewOnce == .opened || viewOnce == .expired ? nil : attachment.map { [$0] },
        viewOnce: viewOnce, savedByUserID: savedBy,
        screenshotAt: screenshot ? createdAt.addingTimeInterval(60) : nil
      )
    }

    static var summary: ThreadChatSummary {
      let newest = messages[messages.count - 1]
      return ThreadChatSummary(
        threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: .couple,
        createdAt: messages[0].createdAt, updatedAt: newest.createdAt, lastMessageID: newest.id,
        lastMessageAt: newest.createdAt, lastMessageSenderUserID: newest.senderUserID,
        lastMessageBody: newest.body)
    }

    static func chatViewModel(service: any ThreadChatServicing) -> ThreadChatViewModel {
      ThreadChatViewModel(
        subject: .couple, coupleID: DeveloperScenarioFixture.coupleID,
        participants: DeveloperCallFixture.participants, service: service
      )
    }
  }

  /// "Just us" with a view-once message in every state, read from a cache on this phone.
  struct DeveloperViewOnceChatScreen: View {
    @State private var viewModel: ThreadChatViewModel?

    var body: some View {
      NavigationStack {
        if let viewModel {
          ThreadChatView(viewModel: viewModel, participants: DeveloperCallFixture.participants)
        }
      }
      .task {
        let cache = InMemoryThreadChatCache()
        let owner = DeveloperScenarioFixture.currentUserID
        await cache.saveSummaries([DeveloperViewOnceFixture.summary], ownerUserID: owner)
        await cache.saveMessages(
          DeveloperViewOnceFixture.messages, ownerUserID: owner, subjectID: ThreadChatSubject.couple.id
        )
        let service = ThreadChatService(
          gateway: DeveloperViewOnceGateway(), cache: cache,
          pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let model = DeveloperViewOnceFixture.chatViewModel(service: service)
        await model.prepare()
        viewModel = model
      }
    }
  }

  /// Robin's photo in the viewer. Opening and keeping it change nothing.
  struct DeveloperViewOnceViewerScreen: View {
    var body: some View {
      if let photo = DeveloperViewOnceFixture.photo("bergen-bryggen") {
        ThreadChatViewOnceViewer(
          attachment: photo, onOpen: { show in show() ? .shown : .takenBack }, onSave: { true },
          onScreenshot: {}, mediaCache: nil
        )
      }
    }
  }

  /// The story editor as the chat's camera opens it, over a photo. Sending finds no server.
  struct DeveloperViewOnceComposerScreen: View {
    @State private var model = StoryComposerModel()
    @State private var destination = ThreadChatViewOnceDestination(
      chat: DeveloperViewOnceFixture.chatViewModel(service: EmptyThreadChatService())
    )

    var body: some View {
      ZStack {
        Color.black.ignoresSafeArea()
        if model.media != nil {
          StoryEditorView(
            model: model, destination: destination, partnerName: "Robin",
            explainer: destination.explainer(partnerName: "Robin"), onPosted: {}
          )
        }
      }
      .preferredColorScheme(.dark)
      .task {
        guard let url = Bundle.main.url(forResource: "scenario-memory-oslo-opera", withExtension: "jpg"),
              let data = try? Data(contentsOf: url)
        else { return }
        _ = await model.restore(.photo(data)) { destination.isCurrent }
      }
      .onDisappear { model.close() }
    }
  }

  /// The server of `chat-view-once`: the chat as the fixture has it, and nothing more.
  private actor DeveloperViewOnceGateway: ThreadChatGateway {
    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) async -> ThreadSummaryPage {
      guard cursor == nil else { return ThreadSummaryPage(changes: [], cursor: nil) }
      let summary = await DeveloperViewOnceFixture.summary
      return ThreadSummaryPage(
        changes: [ThreadSummaryPage.Change(threadID: summary.threadID, summary: summary)],
        cursor: ThreadSummaryCursor(
          coupleID: summary.coupleID, updatedAt: summary.updatedAt, threadID: summary.threadID
        )
      )
    }

    func loadMessages(threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?) async
      -> ThreadChatMessagePage
    {
      ThreadChatMessagePage(messages: await DeveloperViewOnceFixture.messages, hasMore: false)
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
  }
#endif
