import ExyteChat
import SwiftUI

/// The long-press menu on a chat row, like Tidex's. The menu only gets ExyteChat's
/// message, so the choice rests on the row id, who sent it, its text, whether it is a
/// voice message, and whether the server has it yet (see `ThreadChatProjection.make`).
enum ThreadChatMenuAction: MessageMenuAction, Sendable {
    case reply
    case edit
    case copy
    case delete
    case report
    /// Keeps a view-once photo or video in the chat for good.
    case saveToChat
    /// Stars an answer. The star is private to this person (see `FavoritesStore`).
    case favorite
    case unfavorite

    func title() -> String {
        switch self {
        case .reply: String(localized: .dailyChatActionReply)
        case .edit: String(localized: .dailyChatActionEdit)
        case .copy: String(localized: .dailyChatActionCopy)
        case .delete: String(localized: .dailyChatActionDelete)
        case .report: String(localized: .dailyChatActionReport)
        case .saveToChat: String(localized: .chatViewOnceSave)
        case .favorite: String(localized: .favoritesStar)
        case .unfavorite: String(localized: .favoritesRemoveStar)
        }
    }

    func icon() -> Image {
        switch self {
        case .reply: Image(systemName: "arrowshape.turn.up.left")
        case .edit: Image(systemName: "pencil")
        case .copy: Image(systemName: "doc.on.doc")
        case .delete: Image(systemName: "trash")
        case .report: Image(systemName: "flag")
        case .saveToChat: Image(systemName: "bookmark")
        case .favorite: Image(systemName: "star")
        case .unfavorite: Image(systemName: "star.slash")
        }
    }

    /// The answer a row id stands for, `answer-<id>`.
    private static func answerID(ofRow rowID: String) -> UUID? {
        UUID(uuidString: String(rowID.dropFirst(ThreadChatProjection.answerRowPrefix.count)))
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func menuItems(for message: ExyteChat.Message) -> [Self] {
        let hasText = !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isPartner = !message.user.isCurrentUser
        var items: [Self] = []
        if ThreadChatProjection.isDecorationRowID(message.id) { return [] }
        if message.id.hasPrefix(ThreadChatProjection.questionRowPrefix) {
            return hasText ? [.copy] : []
        }
        // A message its sender took back has nothing left to reply to, copy, or report.
        if message.id.hasPrefix(ThreadChatProjection.deletedRowPrefix) { return [] }
        let isOnServer = message.status == .sent
        if message.id.hasPrefix(ThreadChatProjection.viewOnceRowPrefix) {
            return viewOnceItems(
                isPartner: isPartner, isOnServer: isOnServer,
                isUnopened: message.id.hasPrefix(ThreadChatProjection.unopenedViewOnceRowPrefix)
            )
        }
        let isAnswer = message.id.hasPrefix(ThreadChatProjection.answerRowPrefix)
        // Only a message the server has can be replied to or reported. Answers on the page
        // can always be replied to.
        if isAnswer || isOnServer {
            items.append(.reply)
        }
        // Your own text, for five minutes after the server has it. Answers and voice
        // messages never, since their text is what the answer shows or a transcript.
        if !isAnswer, !isPartner, isOnServer, hasText, message.recording == nil,
           Date.now.timeIntervalSince(message.createdAt) <= ThreadChatMessage.editWindow {
            items.append(.edit)
        }
        if hasText {
            items.append(.copy)
        }
        if isAnswer, let answerID = answerID(ofRow: message.id) {
            items.append(FavoritesStore.shared.isFavorite(.answer(answerID)) ? .unfavorite : .favorite)
        }
        // Your own message, whatever it holds and however old it is. One that is still
        // sending or failed is taken out of the send queue instead.
        if !isAnswer, !isPartner {
            items.append(.delete)
        }
        if isPartner, isAnswer || isOnServer {
            items.append(.report)
        }
        return items
    }

    /// What the menu offers on a row. It decides from the row's own data and the same rules
    /// as `menuItems(for:)`, which reads them back from the row id and the message ExyteChat
    /// holds. A row with no actions opens no menu.
    static func items(for row: ThreadChatRow, now: Date = .now) -> [Self] {
        let hasText = !row.copyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch row.kind {
        case .question:
            return hasText ? [.copy] : []
        case .pendingAnswer, .partnerChoiceMatch, .waiting, .subjectHeader, .gameResult, .gameResultRun, .note, .typing:
            return []
        case let .answer(answer, _):
            // Answers on the page can always be replied to. An answer can't be edited or deleted.
            var items: [Self] = [.reply]
            if hasText { items.append(.copy) }
            items.append(FavoritesStore.shared.isFavorite(.answer(answer.answerID)) ? .unfavorite : .favorite)
            if !row.isCurrentUser { items.append(.report) }
            return items
        case let .message(message):
            return messageItems(message, hasText: hasText, isPartner: !row.isCurrentUser, now: now)
        }
    }

    private static func messageItems(
        _ message: ThreadChatMessage, hasText: Bool, isPartner: Bool, now: Date
    ) -> [Self] {
        // A call's row has nothing to reply to, and a message its sender took back has
        // nothing left to reply to, copy, or report.
        if message.isCallOrTalk || message.isDeleted { return [] }
        let isOnServer = !message.isUnsent
        if let viewOnce = message.viewOnce {
            return viewOnceItems(isPartner: isPartner, isOnServer: isOnServer, isUnopened: viewOnce == .unopened)
        }
        var items: [Self] = []
        if isOnServer { items.append(.reply) }
        if !isPartner, isOnServer, hasText, message.voice == nil,
           now.timeIntervalSince(message.createdAt) <= ThreadChatMessage.editWindow {
            items.append(.edit)
        }
        if hasText { items.append(.copy) }
        if !isPartner { items.append(.delete) }
        if isPartner, isOnServer { items.append(.report) }
        return items
    }

    /// A view-once photo or video has no text and takes no reply. Its sender can keep it until
    /// it is opened, and delete it. The partner keeps it from the viewer, and can report it.
    private static func viewOnceItems(isPartner: Bool, isOnServer: Bool, isUnopened: Bool) -> [Self] {
        if isPartner { return isOnServer ? [.report] : [] }
        return (isOnServer && isUnopened ? [.saveToChat] : []) + [.delete]
    }
}
