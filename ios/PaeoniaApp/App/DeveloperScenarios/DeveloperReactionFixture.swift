#if DEBUG
  import SwiftUI

  /// Reactions for the scenarios that show a reaction beside another mark, such as a star or a button.
  enum DeveloperReactionFixture {
    static func fromPartner(_ emoji: String, on target: ReactionTarget) -> ReactionRow {
      ReactionRow(
        target: target, reaction: EmojiReaction(userID: DeveloperScenarioFixture.partnerUserID, emoji: emoji)
      )
    }

    static func fromMe(_ emoji: String, on target: ReactionTarget) -> ReactionRow {
      ReactionRow(
        target: target, reaction: EmojiReaction(userID: DeveloperScenarioFixture.currentUserID, emoji: emoji)
      )
    }

    static func store(_ rows: [ReactionRow]) -> ReactionStore {
      ReactionStore(cache: DeveloperReactionsCache(rows: rows), gateway: DeveloperReactionGateway())
    }

    /// The drawing on the Home tile in the scenarios about a reaction to it.
    static func homeDrawing(for scenario: DeveloperScenario) -> DeveloperHomeDrawing? {
      switch scenario {
      case .homeDrawingReacted: DeveloperHomeDrawing(author: DeveloperScenarioFixture.currentUserID)
      case .homeDrawingToReactTo: DeveloperHomeDrawing(author: DeveloperScenarioFixture.partnerUserID)
      default: nil
      }
    }

    static func store(
      for scenario: DeveloperScenario, drawing: DeveloperHomeDrawing?, memories: [MemoryRecord]
    ) -> ReactionStore {
      if scenario == .homeDrawingReacted, let drawing {
        return store([fromPartner("😮", on: .widgetDrawing(drawing.revisionID))])
      }
      guard scenario == .memoriesCards else { return store([]) }
      return store(memories.map { fromPartner("❤️", on: .memory($0.snapshot.memoryID)) })
    }
  }

  extension View {
    /// Gives a screen outside the tabs the reactions `rows`, as `MainTabView` gives the real ones.
    func developerReactions(_ rows: [ReactionRow]) -> some View {
      modifier(DeveloperReactions(store: DeveloperReactionFixture.store(rows)))
    }
  }

  private struct DeveloperReactions: ViewModifier {
    @State var store: ReactionStore

    func body(content: Content) -> some View {
      content
        .environment(store)
        .task {
          await store.configure(ownerUserID: DeveloperScenarioFixture.currentUserID, partnerName: "Robin")
        }
    }
  }
#endif
