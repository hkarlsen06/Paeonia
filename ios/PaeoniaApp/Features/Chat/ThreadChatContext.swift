import SwiftUI

/// What a memory's comments or a story's replies need to open as a chat: the couple, both
/// partners' names, the chat service, the sync that sends queued messages, and the report
/// flow. The Questions tab opens story chats with it too, and builds its question chats
/// from the daily view model. The tab view sets this once, so the Memories, Stories and
/// Questions screens need none of it passed down.
struct ThreadChatContext: Equatable {
    /// Reference-typed action bridge held by `MainTabModels` so `MainTabView` updates can
    /// refresh closures in place without changing `ThreadChatContext` equality and forcing
    /// all `@Environment(\.threadChatContext)` consumers to re-evaluate.
    @MainActor
    final class ActionBridge {
        var gamePreview: (@MainActor (GameKind) async -> GameChatPreview?)?
        var syncAfterLocalChange: (@MainActor () async -> Void)?
        var openGameChat: (@MainActor (GameKind, GameConversationSource?, GameConversationResult?) -> Void)?
        var chatVisibilityChanged: (@MainActor (ThreadChatSubject, Bool) -> Void)?
        var preservesGamePresentation: @MainActor (GameKind) -> Bool = { _ in false }
        var onReportedAndLeft: () -> Void = {}
        /// Turns location sharing on, from the partner's ask for it.
        var shareLocation: (@MainActor () async -> Void)?
        /// Where a chat opened from Search should scroll to.
        let landings = ThreadChatLandings()
    }

    var coupleID: UUID?
    var participants = DailyChallengeParticipants()
    var summaries: ThreadChatSummaries?
    /// The couple's memories, so an open memory's chat shows a note the moment it changes.
    var memories: MemoriesViewModel?
    var gamePreview: (@MainActor (GameKind) async -> GameChatPreview?)?
    var gameDrawings: GameHistoryDrawings?
    var service: (any ThreadChatServicing)?
    var operationProvider: (any SyncClientOperationProviding)?
    var syncAfterLocalChange: (@MainActor () async -> Void)?
    var reporting = ChatReporting()
    var openGameChat: (@MainActor (GameKind, GameConversationSource?, GameConversationResult?) -> Void)?
    var chatVisibilityChanged: (@MainActor (ThreadChatSubject, Bool) -> Void)?
    var preservesGamePresentation: @MainActor (GameKind) -> Bool = { _ in false }
    var actionBridge: ActionBridge?

    static func == (lhs: ThreadChatContext, rhs: ThreadChatContext) -> Bool {
        // Inline ad-hoc closures (previews/tests without a shared ActionBridge) always diff as changed.
        guard let lhsBridge = lhs.actionBridge, let rhsBridge = rhs.actionBridge, lhsBridge === rhsBridge else {
            return false
        }
        return lhs.coupleID == rhs.coupleID
            && lhs.participants == rhs.participants
            && lhs.summaries === rhs.summaries
            && lhs.memories === rhs.memories
            && (lhs.gameDrawings?.store as AnyObject?) === (rhs.gameDrawings?.store as AnyObject?)
            && (lhs.gameDrawings?.transfer as AnyObject?) === (rhs.gameDrawings?.transfer as AnyObject?)
            && (lhs.service as AnyObject?) === (rhs.service as AnyObject?)
            && (lhs.operationProvider as AnyObject?) === (rhs.operationProvider as AnyObject?)
            && (lhs.reporting.service as AnyObject?) === (rhs.reporting.service as AnyObject?)
            && (lhs.reporting.operationProvider as AnyObject?) === (rhs.reporting.operationProvider as AnyObject?)
    }

    /// Whether chats can open at all. Previews and a phone without a couple have none.
    var isAvailable: Bool {
        coupleID != nil && participants.currentUserID != nil
    }

    /// The chat view model for `subject`, read from this phone's copy so its first frame is complete.
    /// Nil without a couple.
    @MainActor
    func makeViewModel(subject: ThreadChatSubject, header: ThreadChatHeader?) async -> ThreadChatViewModel? {
        guard let coupleID else { return nil }
        let viewModel = ThreadChatViewModel(
            subject: subject,
            coupleID: coupleID,
            header: header,
            participants: participants,
            service: service,
            operationProvider: operationProvider,
            syncAfterLocalChange: syncAfterLocalChange
        )
        await viewModel.prepare()
        return viewModel
    }
}

/// What reporting a chat message needs. The same pieces the Questions tab hands to its chat.
struct ChatReporting {
    var service: (any PrivacySafetyServicing)?
    var operationProvider: (any SyncClientOperationProviding)?
    var onReportedAndLeft: () -> Void = {}
}

extension EnvironmentValues {
    @Entry var threadChatContext = ThreadChatContext()
}
