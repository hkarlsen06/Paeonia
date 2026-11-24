import SwiftUI

/// Opens the game's chat through the root. On a game screen it opens as a sheet over the game.
/// It also shows whether the partner is in that chat, and when they type, so a slow move has a reason.
struct GameConversationButton: View {
    let kind: GameKind
    var source: GameConversationSource?
    var result: GameConversationResult?

    @Environment(\.threadChatContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(source: GameConversationSource, result: GameConversationResult? = nil) {
        kind = source.kind
        self.source = source
        self.result = result
    }

    init(kind: GameKind) {
        self.kind = kind
    }

    private var subject: ThreadChatSubject? {
        context.coupleID.map { .game(GameChatSubject(coupleID: $0, kind: kind)) }
    }

    private var resolvedTitle: LocalizedStringResource {
        guard let subject else { return .gamesConversationOpen }
        return context.summaries?.summary(for: subject) == nil ? .gamesConversationStart : .gamesConversationOpen
    }

    var body: some View {
        if context.isAvailable, context.openGameChat != nil {
            PartnerChatButton(subject: subject, title: resolvedTitle, identifier: "game.conversation.open") {
                SwipeLessons[.gameChat].openedWithButton(peeksCanShow: !reduceMotion)
                context.openGameChat?(kind, source, result)
            }
        }
    }
}

extension View {
    func gameConversationToolbar(_ source: GameConversationSource?, result: GameConversationResult? = nil)
        -> some View
    {
        toolbar {
            if let source {
                ToolbarItem(placement: .topBarTrailing) {
                    GameConversationButton(source: source, result: result)
                }
            }
        }
    }
}

extension ThreadChatHeader {
    static func game(_ subject: GameChatSubject) -> Self {
        Self(eyebrow: String(localized: .gamesConversationGame), title: String(localized: subject.kind.name),
             detail: nil, media: nil, gameSubject: subject)
    }
}

nonisolated struct GameConversationRequest: Encodable {
    let coupleID: UUID
    let source: GameConversationSource
    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case source = "p_source"
    }
}
