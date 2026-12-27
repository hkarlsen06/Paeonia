import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ThreadChatEditTests {
    private func ownMessage(
        _ fixture: ChatTestFixture,
        id: UUID? = nil,
        sentAgo seconds: TimeInterval = 30
    ) -> ThreadChatMessage {
        ThreadChatMessage(
            id: id ?? fixture.messageID,
            threadID: fixture.threadID,
            subjectID: fixture.question.questionID,
            senderUserID: fixture.ownerUserID,
            body: "Se you soon",
            createdAt: Date.now.addingTimeInterval(-seconds),
            clientOperationID: nil,
            delivery: .sent
        )
    }

    @Test func onlyYourOwnSentTextInsideFiveMinutesCanBeEdited() {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        let fresh = ownMessage(fixture)
        let partners = ThreadChatMessage(
            id: UUID(), threadID: fresh.threadID, subjectID: fresh.subjectID,
            senderUserID: fixture.partnerUserID, body: "Hi", createdAt: fresh.createdAt,
            clientOperationID: nil, delivery: .sent
        )
        var voice = fresh
        voice.voice = ThreadChatVoice(mediaAssetID: UUID(), durationMs: 1_000)

        #expect(viewModel.canEdit(fresh))
        #expect(!viewModel.canEdit(ownMessage(fixture, sentAgo: ThreadChatMessage.editWindow + 1)))
        #expect(!viewModel.canEdit(partners))
        #expect(!viewModel.canEdit(voice))
    }

    @Test func savingSendsTheNewTextAndEndsTheEdit() async {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        var message = ownMessage(fixture)
        let revision = UUID()
        message.bodyRevision = revision

        viewModel.startEditing(message)
        #expect(viewModel.editTarget?.id == message.id)

        #expect(await viewModel.saveEdit("  See you soon  ") == .saved)
        #expect(await fixture.gateway.lastEdit?.body == "See you soon")
        #expect(await fixture.gateway.lastEdit?.messageID == message.id)
        #expect(await fixture.gateway.lastEditRevision == revision)
        #expect(viewModel.editTarget == nil)
    }

    /// The edit ends by itself when the message is deleted, here or on another phone.
    @Test func anEditThatEndsPutsBackWhatWasTypedBefore() {
        var draft = ThreadChatEditDraft()
        #expect(draft.text(editing: "secret", over: "hello") == "secret")
        #expect(draft.text(editing: nil, over: "secret, changed") == "hello")
        #expect(draft.text(editing: "other", over: "") == "other")
        #expect(draft.text(editing: nil, over: "other").isEmpty)
    }

    @Test(arguments: [false, true])
    func aLateReplyCannotCloseTheNextEdit(windowClosed: Bool) async {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        let next = ownMessage(fixture, id: UUID())
        viewModel.startEditing(ownMessage(fixture))
        if windowClosed { await fixture.gateway.setEditError(EditWindowServerError()) }
        await fixture.gateway.beforeNextEditReply {
            viewModel.cancelEdit()
            viewModel.startEditing(next)
        }

        let outcome = await viewModel.saveEdit("See you soon")
        #expect(outcome == (windowClosed ? .windowClosed : .saved))
        #expect(viewModel.editTarget?.id == next.id)
    }

    @Test func aFailedSaveKeepsEditingAndSaysSo() async {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        await fixture.gateway.setFailure(true)
        viewModel.startEditing(ownMessage(fixture))

        #expect(await viewModel.saveEdit("See you soon") == .failed)
        #expect(viewModel.editTarget != nil)
        #expect(viewModel.notice == .editFailed(.other))
    }

    @Test func theServerClosingTheWindowEndsTheEdit() async {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        await fixture.gateway.setEditError(EditWindowServerError())
        viewModel.startEditing(ownMessage(fixture))

        #expect(await viewModel.saveEdit("See you soon") == .windowClosed)
        #expect(viewModel.editTarget == nil)
        #expect(viewModel.notice == .editWindowClosed)
    }

    /// Reads like the server's refusal once the error is turned into text.
    private struct EditWindowServerError: Error, CustomStringConvertible {
        var description: String { "23514 messages can only be edited for 5 minutes after sending" }
    }
}

struct ThreadChatMergeTests {
    @Test func mergeOrdersMessagesAndKeepsOneCopyPerOperation() throws {
        let subjectID = UUID()
        let senderID = UUID()
        let operationID = UUID()
        let first = ThreadChatMessage(
            id: UUID(),
            threadID: UUID(),
            subjectID: subjectID,
            senderUserID: senderID,
            body: "First",
            createdAt: Date(timeIntervalSince1970: 1),
            clientOperationID: nil,
            delivery: .sent
        )
        let confirmed = ThreadChatMessage(
            id: UUID(),
            threadID: UUID(),
            subjectID: subjectID,
            senderUserID: senderID,
            body: "Second",
            createdAt: Date(timeIntervalSince1970: 2),
            clientOperationID: operationID,
            delivery: .sent
        )
        let optimistic = ThreadChatMessage(
            id: operationID,
            threadID: nil,
            subjectID: subjectID,
            senderUserID: senderID,
            body: "Second",
            createdAt: Date(timeIntervalSince1970: 2),
            clientOperationID: operationID,
            delivery: .sending
        )

        let merged = ThreadChatMessage.visibleOrdered(
            remote: [confirmed, first],
            optimistic: [optimistic]
        )

        #expect(merged.map(\.body) == ["First", "Second"])
    }
}

struct ThreadChatReadMarkTests {
    private let me = UUID()
    private let partner = UUID()
    private let sentAt = Date(timeIntervalSince1970: 1_000)
    private let newestID = UUID(uuidString: "ffffffff-ffff-ffff-ffff-ffffffffffff") ?? UUID()

    private func cursor(_ date: Date) -> ThreadChatMessageCursor {
        ThreadChatMessageCursor(createdAt: date, messageID: newestID)
    }

    private func summary(threadID: UUID = UUID(), sender: UUID?) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: threadID,
            coupleID: UUID(),
            subject: .question(UUID()),
            createdAt: sentAt,
            updatedAt: sentAt,
            lastMessageID: sender == nil ? nil : UUID(),
            lastMessageAt: sender == nil ? nil : sentAt,
            lastMessageSenderUserID: sender,
            lastMessageBody: sender == nil ? nil : "Hi"
        )
    }

    @Test func onlyAPartnerMessageNewerThanTheReadMarkIsUnread() {
        let fromPartner = summary(sender: partner)

        #expect(fromPartner.isUnread(by: me, readThrough: nil))
        #expect(fromPartner.isUnread(by: me, readThrough: cursor(sentAt.addingTimeInterval(-1))))
        #expect(!fromPartner.isUnread(by: me, readThrough: cursor(sentAt)))
        #expect(!summary(sender: me).isUnread(by: me, readThrough: nil))
        #expect(!summary(sender: nil).isUnread(by: me, readThrough: nil))
    }

    @Test func equalTimestampsKeepTheHigherUnreadMessageIDOutstanding() throws {
        let earlier = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let later = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        var fromPartner = ThreadChatSummary(
            threadID: UUID(), coupleID: UUID(), subject: .question(UUID()), createdAt: sentAt,
            updatedAt: sentAt, lastMessageID: later, lastMessageAt: sentAt,
            lastMessageSenderUserID: partner, lastMessageBody: "Second"
        )
        let firstCursor = ThreadChatMessageCursor(createdAt: sentAt, messageID: earlier)
        let secondCursor = ThreadChatMessageCursor(createdAt: sentAt, messageID: later)
        #expect(fromPartner.isUnread(by: me, readThrough: firstCursor))
        #expect(!fromPartner.isUnread(by: me, readThrough: secondCursor))
        fromPartner.viewerReadThroughAt = sentAt
        fromPartner.viewerReadThroughMessageID = earlier
        #expect(fromPartner.isUnread(by: me, readThrough: nil))
        fromPartner.viewerReadThroughMessageID = later
        #expect(!fromPartner.isUnread(by: me, readThrough: nil))
    }

    @Test func theFileCacheKeepsTheNewestReadMarkUntilAPurge() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatReadMarks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let threadID = UUID()

        #expect(await cache.markRead(ownerUserID: me, threadID: threadID, through: cursor(sentAt)))
        let movedBack = await cache.markRead(ownerUserID: me, threadID: threadID, through: cursor(sentAt - 5))
        #expect(!movedBack)
        let reopened = FileThreadChatCache(directoryURL: directory)
        #expect(await reopened.readMarks(ownerUserID: me) == [threadID: cursor(sentAt)])
        #expect(await cache.readMarks(ownerUserID: partner).isEmpty)

        await cache.clearAll()
        #expect(await cache.readMarks(ownerUserID: me).isEmpty)
    }

    @Test func theFileCacheAdvancesTheMessageIDWithinOneTimestamp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let threadID = UUID()
        let lowerID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let higherID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let lower = ThreadChatMessageCursor(createdAt: sentAt, messageID: lowerID)
        let higher = ThreadChatMessageCursor(createdAt: sentAt, messageID: higherID)

        #expect(await cache.markRead(ownerUserID: me, threadID: threadID, through: lower))
        #expect(await cache.markRead(ownerUserID: me, threadID: threadID, through: higher))
        let reopened = FileThreadChatCache(directoryURL: directory)
        #expect(await reopened.readMarks(ownerUserID: me)[threadID] == higher)
        #expect(await cache.markRead(ownerUserID: me, threadID: threadID, through: lower) == false)
    }

    @Test func aSavedReadMarkKeepsTheServerMilliseconds() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatReadMarks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let threadID = UUID()
        let serverTime = try PaeoniaConvexClient.decoder.decode(
            Date.self,
            from: Data(#""2026-10-11T12:00:00.456Z""#.utf8)
        )

        await FileThreadChatCache(directoryURL: directory)
            .markRead(ownerUserID: me, threadID: threadID, through: cursor(serverTime))
        let readThrough = await FileThreadChatCache(directoryURL: directory).readMarks(ownerUserID: me)[threadID]

        // The thread list from the server carries the same milliseconds, so the chat stays read.
        #expect(readThrough == cursor(serverTime))
    }

    @Test func aReadOnAnotherDeviceClearsTheUnreadMark() {
        var fromPartner = summary(sender: partner)
        fromPartner.viewerReadThroughAt = sentAt
        fromPartner.viewerReadThroughMessageID = fromPartner.lastMessageID

        #expect(!fromPartner.isUnread(by: me, readThrough: nil))
        #expect(!fromPartner.isUnread(by: me, readThrough: cursor(sentAt - 5)))
    }

    @Test func aFinishedCallKeepsAnEarlierUnreadMessageUnread() {
        var call = summary(sender: partner)
        call.lastMessageCall = ThreadChatCall(outcome: .completed, durationSeconds: 60)
        #expect(!call.isUnread(by: me, readThrough: nil))

        call.hasUnread = true
        #expect(call.isUnread(by: me, readThrough: nil))
        #expect(call.isUnread(by: me, readThrough: cursor(sentAt - 5)))
        #expect(!call.isUnread(by: me, readThrough: cursor(sentAt)))
    }

    @Test func aCallThePersonDeclinedNeverMarksTheChatUnread() {
        var call = summary(sender: partner)
        call.lastMessageCall = ThreadChatCall(outcome: .missed, durationSeconds: nil)
        #expect(call.isUnread(by: me, readThrough: nil))

        call.lastMessageCall = ThreadChatCall(outcome: .missed, durationSeconds: nil, end: .declined)
        #expect(!call.isUnread(by: me, readThrough: nil))
        // An earlier unread message under it still counts.
        call.hasUnread = true
        #expect(call.isUnread(by: me, readThrough: nil))
    }

    @Test func aCallCardDecodesPhotosGamesAndDailyQuestionAndIgnoresUnknownGames() throws {
        let memoryID = UUID()
        let photoID = UUID()
        let instanceID = UUID()
        let questionID = UUID()
        let data = Data("""
        {
            "outcome": "completed",
            "duration_seconds": 2520,
            "is_video": true,
            "memory_id": "\(memoryID.uuidString)",
            "photo_media_asset_ids": ["\(photoID.uuidString)"],
            "games": ["connect_four", "future_game_kind"],
            "daily_question": {
                "instance_id": "\(instanceID.uuidString)",
                "question_id": "\(questionID.uuidString)",
                "short_prompt_en": "A small moment today",
                "short_prompt_nb": "Et lite øyeblikk i dag",
                "both_answered": true
            }
        }
        """.utf8)

        let decoded = try JSONDecoder().decode(ThreadChatCall.self, from: data)
        #expect(decoded.hasCardContent)
        #expect(decoded.memoryID == memoryID)
        #expect(decoded.photoMediaAssetIDs == [photoID])
        #expect(decoded.games == [.connectFour])
        #expect(decoded.dailyQuestion?.instanceID == instanceID)
        #expect(decoded.dailyQuestion?.questionID == questionID)
        #expect(decoded.dailyQuestion?.bothAnswered == true)
        #expect(decoded.dailyQuestion?.shortPrompt(for: Locale(identifier: "nb")) == "Et lite øyeblikk i dag")
        #expect(decoded.dailyQuestion?.shortPrompt(for: Locale(identifier: "en")) == "A small moment today")

        let plainData = Data(#"{"outcome":"completed","duration_seconds":120,"is_video":false}"#.utf8)
        let plain = try JSONDecoder().decode(ThreadChatCall.self, from: plainData)
        #expect(!plain.hasCardContent)
        #expect(plain.photoMediaAssetIDs.isEmpty)
        #expect(plain.games.isEmpty)
        #expect(plain.dailyQuestion == nil)
    }

    @Test func theFileCacheKeepsSeenPartnerAnswersUntilAPurge() async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatReadMarks-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let instanceID = UUID()

        #expect(await cache.markPartnerAnswerSeen(ownerUserID: me, instanceID: instanceID))
        let markedAgain = await cache.markPartnerAnswerSeen(ownerUserID: me, instanceID: instanceID)
        #expect(!markedAgain)
        let reopened = FileThreadChatCache(directoryURL: directory)
        #expect(await reopened.seenPartnerAnswers(ownerUserID: me) == [instanceID])
        #expect(await cache.seenPartnerAnswers(ownerUserID: partner).isEmpty)

        await cache.clearAll()
        #expect(await cache.seenPartnerAnswers(ownerUserID: me).isEmpty)
    }
}
