import Foundation
import UserNotifications

/// The buttons under a notification, set up in `PaeoniaNotificationCategory`.
nonisolated enum PaeoniaNotificationActionID {
    /// Type a reply to a chat message right from the notification.
    static let reply = "paeonia.reply"
    /// Send a heart to the message or drawing.
    static let heart = "paeonia.heart"
    /// Under "Reply to Robin?" after a declined call: "I'll call you in 10 min".
    static let declinedCallLater = "paeonia.declinedCall.later"
    /// "Can't talk right now, text me".
    static let declinedCallTextMe = "paeonia.declinedCall.textMe"
    /// A message the person types.
    static let declinedCallWrite = "paeonia.declinedCall.write"
    /// Call the partner who asked to talk. It opens the app, which starts the call.
    static let talkNow = "paeonia.talk.now"
    /// Answer an ask to talk with "In 10 min", without opening the app.
    static let talkSoon = "paeonia.talk.soon"
    /// Answer an ask to talk with a time tonight. It opens the app to pick the time.
    static let talkTonight = "paeonia.talk.tonight"
    /// Call the partner when a planned call's time comes. It opens the app, which starts the call.
    static let call = "paeonia.call"
    /// Call the partner back under a missed call. It opens the app, which starts the call, with video
    /// for a missed video call.
    static let callBack = "paeonia.callBack"

    /// The buttons that run without opening the app.
    static func isQuickAction(_ identifier: String) -> Bool {
        [reply, heart, declinedCallLater, declinedCallTextMe, declinedCallWrite, talkSoon].contains(identifier)
    }
}

nonisolated extension CallStartRequest {
    /// Call back under a missed call, Now under an ask to talk and Call under a planned call's reminder.
    /// Nil for any other button, and for an alert that doesn't say whose it is.
    init?(actionID: String, push: NotificationQuickActionPush, isVideo: Bool) {
        guard let coupleID = push.coupleID else { return nil }
        switch actionID {
        case PaeoniaNotificationActionID.callBack:
            self.init(video: isVideo, source: .paeonia, callee: .couple(coupleID))
        case PaeoniaNotificationActionID.talkNow, PaeoniaNotificationActionID.call:
            self.init(video: false, source: .agreed, callee: .couple(coupleID))
        default:
            return nil
        }
    }
}

/// What a quick action needs from the push. It is copied off `userInfo` because that is
/// not `Sendable`, and the action runs in a task. Every key is one the server puts in the
/// payload of the push (`handleThreadMessageCreated`, `enqueueWidgetUpdateAlert`, and
/// `endCall` for a missed call), which the notification service extension keeps
/// when it rewrites an alert.
nonisolated struct NotificationQuickActionPush: Sendable, Equatable {
    let type: String?
    /// Where the push opens. `chat` is the couple chat, which has no subject id.
    let route: String?
    let coupleID: UUID?
    let threadID: UUID?
    let messageID: UUID?
    let questionID: UUID?
    let memoryID: UUID?
    let storyID: UUID?
    let revisionID: UUID?
    let gameKind: GameKind?
    /// The declined call of a reply notification, which the phone posted itself.
    let callID: UUID?
    /// Who rang in that call. Nil in a notification that an earlier build posted.
    let callerUserID: UUID?

    init(userInfo: [AnyHashable: Any]) {
        func uuid(_ key: String) -> UUID? {
            (userInfo[key] as? String).flatMap(UUID.init(uuidString:))
        }
        type = userInfo["type"] as? String
        route = userInfo["route"] as? String
        coupleID = uuid("couple_id")
        threadID = uuid("thread_id")
        messageID = uuid("message_id")
        questionID = uuid("question_id")
        memoryID = uuid("memory_id")
        storyID = uuid("story_id")
        revisionID = uuid("revision_id")
        callID = uuid("call_id")
        callerUserID = uuid("caller_user_id")
        gameKind = (userInfo["game_kind"] as? String).flatMap(GameKind.init(rawValue:))
    }

    /// Whether a typed reply can answer the push: a chat message, or a missed call, whose
    /// push carries the couple chat's thread.
    var takesReply: Bool {
        type == "thread_message_sent" || type == "missed_call"
    }

    /// The missed call's row a reply from the push answers. Its message id is the call's id. A
    /// reply sent while declining quotes the call too (`calls:decline_call`), so the caller cannot
    /// tell the two apart by the quote.
    var repliedCall: ThreadChatItemID? {
        type == "missed_call" ? messageID.map(ThreadChatItemID.message) : nil
    }

    /// The question, memory, story or game discussed in a message push, or the couple chat.
    /// A missed call is a row in the couple chat.
    var chatSubject: ThreadChatSubject? {
        if takesReply, route == "chat" { return .couple }
        if let questionID { return .question(questionID) }
        if let memoryID { return .memory(memoryID) }
        if let storyID { return .story(storyID) }
        if let gameKind, let coupleID { return .game(GameChatSubject(coupleID: coupleID, kind: gameKind)) }
        return nil
    }

    /// What the heart goes on: a chat message or the drawing's revision. Nil for a push that has
    /// nothing to react to.
    var reactionTarget: ReactionTarget? {
        switch type {
        case "thread_message_sent": messageID.map(ReactionTarget.threadMessage)
        case "widget_updated": revisionID.map(ReactionTarget.widgetDrawing)
        default: nil
        }
    }
}

/// Runs the buttons under a notification while the app may be closed. The delegate calls it
/// from `userNotificationCenter(_:didReceive:)`.
///
/// A reply goes into the same offline outbox as a message typed in the chat, then the outbox
/// sends once. If the phone is offline or iOS stops the app first, the reply stays in the
/// outbox and the app sends it the next time it opens. Both actions need an unlocked phone
/// (`authenticationRequired`) and the signed-in account the app already holds. A reply or a
/// heart that cannot even be saved or sent tells the person with a notification, so nothing
/// they wrote disappears without a word.
nonisolated enum NotificationQuickActionHandler {
    static let heart = "\u{2764}\u{FE0F}"
    /// iOS lets a background launch run about 30 seconds. This leaves room to report a failure.
    private static let sendTimeout: Duration = .seconds(15)

    static func handle(actionID: String, replyText: String?, push: NotificationQuickActionPush) async {
        switch actionID {
        case PaeoniaNotificationActionID.reply:
            await reply(replyText, to: push)
        case PaeoniaNotificationActionID.heart:
            await sendHeart(to: push)
        case PaeoniaNotificationActionID.declinedCallLater:
            await replyToDeclinedCall(String(localized: .callsReplyCallLater), push)
        case PaeoniaNotificationActionID.declinedCallTextMe:
            await replyToDeclinedCall(String(localized: .callsReplyTextMe), push)
        case PaeoniaNotificationActionID.declinedCallWrite:
            await replyToDeclinedCall(replyText, push)
        case PaeoniaNotificationActionID.talkSoon:
            await answerTalkSoon(push)
        default:
            break
        }
    }

    // MARK: - Declined call

    /// Sends a message for the call the person declined, from "Reply to Robin?". It goes to the
    /// server as the call's decline reply, which writes it in "Just us" right under the call.
    private static func replyToDeclinedCall(_ text: String?, _ push: NotificationQuickActionPush) async {
        let body = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return }
        guard let callID = push.callID, let ownerUserID = await signedInUserID(),
              let coupleID = await currentCoupleID(ownerUserID: ownerUserID, calledBy: push.callerUserID)
        else {
            await FailureNotice.post(.replyNotSent)
            return
        }
        let account = CallFollowUp.Account(userID: ownerUserID, coupleID: coupleID)
        do {
            try await CallFollowUp.queueDeclineReply(body, callID: callID, from: account)
        } catch {
            await FailureNotice.post(.replyNotSent)
            return
        }
        await CallFollowUp.flush(from: account)
    }

    /// The couple the signed-in person is in, as this phone last read it.
    private static func currentCoupleID(ownerUserID: UUID, calledBy caller: UUID? = nil) async -> UUID? {
        guard let local = PaeoniaLocalStore.sharedIfAvailable else { return nil }
        return await coupleID(
            of: ownerUserID, calledBy: caller, in: SwiftDataAccessSyncSnapshotRepository(container: local.container),
            notes: UserDefaultsRootDeviceOwnerStore()
        )
    }

    /// Nil when the app would delete what is saved for the couple in `store`, unsent. The phone still
    /// holds a former couple's content, or `caller` is a new partner whom it hasn't heard of yet.
    @MainActor
    static func coupleID(
        of ownerUserID: UUID, calledBy caller: UUID?, in store: any AccessSyncSnapshotPersisting,
        notes: any RootDeviceOwnerStoring
    ) async -> UUID? {
        guard let saved = try? await store.load(ownerUserID: ownerUserID)?.relationshipState,
              caller == nil || caller == saved.partnerUserID, notes.canOpen(saved.coupleID) else { return nil }
        return saved.coupleID
    }

    // MARK: - Reply

    private static func reply(_ text: String?, to push: NotificationQuickActionPush) async {
        let body = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return }
        guard push.takesReply,
              let coupleID = push.coupleID,
              push.threadID != nil,
              let ownerUserID = await signedInUserID(),
              await currentCoupleID(ownerUserID: ownerUserID) == coupleID
        else {
            await FailureNotice.post(.replyNotSent)
            return
        }

        do {
            guard let subject = push.chatSubject else {
                await FailureNotice.post(.replyNotSent)
                return
            }
            try await replyInChat(body, to: push, subject: subject, ownerUserID: ownerUserID)
        } catch {
            await FailureNotice.post(.replyNotSent)
            return
        }
        await flushOutbox(ownerUserID: ownerUserID, coupleID: coupleID)
    }

    /// Queues the reply like a message typed in the chat. `push` has the couple and the thread.
    /// The chat can be a question's, a memory's comments or a story's replies.
    private static func replyInChat(
        _ body: String,
        to push: NotificationQuickActionPush,
        subject: ThreadChatSubject,
        ownerUserID: UUID
    ) async throws {
        guard let coupleID = push.coupleID, let threadID = push.threadID else {
            throw ThreadChatServiceError.unavailable
        }
        let service = ThreadChatServiceFactory.makeDefault()
        let operation = await SyncClientOperationFactory.shared.makeOperation()
        _ = try await service.queueMessage(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            subject: subject,
            threadID: threadID,
            body: body,
            attachments: nil,
            createThread: false,
            replyTo: push.repliedCall,
            operation: operation
        )
        // The reply reads the pushed message, not messages that arrived after it.
        if let messageID = push.messageID {
            await markChatMessageRead(
                service: service,
                ownerUserID: ownerUserID,
                subjectID: subject.id,
                threadID: threadID,
                messageID: messageID
            )
        }
    }

    private static func markChatMessageRead(
        service: any ThreadChatServicing,
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID,
        messageID: UUID
    ) async {
        let cached = await service.cachedMessages(ownerUserID: ownerUserID, subjectID: subjectID)
        if let message = cached.first(where: { $0.id == messageID }) {
            await service.markThreadRead(
                ownerUserID: ownerUserID, threadID: threadID,
                through: ThreadChatMessageCursor(createdAt: message.createdAt, messageID: messageID)
            )
        }
        await service.markThreadReadOnServer(threadID: threadID, messageID: messageID)
    }

    /// Sends the outbox once, with a service of its own, because a launch in the background
    /// has no signed-in screen to do it. Sending the same operation twice is safe, since the
    /// server runs each client operation once.
    static func flushOutbox(ownerUserID: UUID, coupleID: UUID) async {
        guard PaeoniaLocalStore.isReadable else { return }
        let sync = PaeoniaSyncService(liveSync: nil)
        await sync.configure(session: SyncSession(userID: ownerUserID, activeCoupleID: coupleID))
        await sync.flushPendingWrites(timeout: sendTimeout)
    }

    /// Tells the person with a notification that a message they sent from outside the chat
    /// could not be saved. Never put the unsent message on the Lock Screen.
    static func reportReplyNotSent() async {
        await FailureNotice.post(.replyNotSent)
    }

    // MARK: - Heart

    private static func sendHeart(to push: NotificationQuickActionPush) async {
        guard let target = push.reactionTarget, let coupleID = push.coupleID,
              let ownerUserID = await signedInUserID(),
              await currentCoupleID(ownerUserID: ownerUserID) == coupleID else {
            await FailureNotice.post(.heartNotSent)
            return
        }
        do {
            try await LiveReactionGateway().setReaction(heart, on: target)
        } catch {
            await FailureNotice.post(.heartNotSent)
            return
        }
        // Reacting to a message from its notification reads that message, like replying does.
        if push.type == "thread_message_sent",
           let threadID = push.threadID,
           let messageID = push.messageID,
           let subject = push.chatSubject {
            await markChatMessageRead(
                service: ThreadChatServiceFactory.makeDefault(),
                ownerUserID: ownerUserID,
                subjectID: subject.id,
                threadID: threadID,
                messageID: messageID
            )
        }
    }

    // MARK: - Ask to talk

    private static func answerTalkSoon(_ push: NotificationQuickActionPush) async {
        guard push.type == "talk_asked", let messageID = push.messageID, let coupleID = push.coupleID,
              let ownerUserID = await signedInUserID(),
              await currentCoupleID(ownerUserID: ownerUserID) == coupleID else {
            await FailureNotice.post(.talkNotAnswered)
            return
        }
        do {
            try await LiveTalkGateway().answer(messageID: messageID, with: .inTenMinutes)
        } catch {
            await FailureNotice.post(.talkNotAnswered)
        }
    }

    // MARK: - Account

    /// The user the app is signed in as, once Clerk has read its saved session. Nil when
    /// nobody is signed in or the phone is not paired, so an action never runs as someone else.
    private static func signedInUserID() async -> UUID? {
        guard await PaeoniaClerk.loadedAccountID(timeout: .seconds(8)) != nil else { return nil }
        return WidgetSyncIdentityStore.shared.load().currentUserID
    }
}

/// Only fixed, localized copy may reach Notification Center.
private nonisolated enum FailureNotice {
    enum Kind {
        case replyNotSent
        case heartNotSent
        case talkNotAnswered
    }

    static func post(_ kind: Kind) async {
        let content = UNMutableNotificationContent()
        switch kind {
        case .replyNotSent:
            content.title = String(localized: .notificationsQuickActionReplyFailedTitle)
            content.body = String(localized: .notificationsQuickActionReplyFailedMessage)
        case .heartNotSent:
            content.title = String(localized: .notificationsQuickActionHeartFailedTitle)
            content.body = String(localized: .notificationsQuickActionHeartFailedMessage)
        case .talkNotAnswered:
            content.title = String(localized: .notificationsQuickActionTalkFailedTitle)
            content.body = String(localized: .notificationsQuickActionTalkFailedMessage)
        }
        content.threadIdentifier = "quick-action-failed"
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }
}
