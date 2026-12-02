import ExyteChat
import Foundation
import Testing
@testable import PaeoniaApp

/// The chat's own list and menu replace ExyteChat's, which decide from ExyteChat's messages.
/// These tests hold the new data to the old until the swap, and go with ExyteChat.
@MainActor
struct ThreadChatExyteEquivalenceTests {
    private let me = UUID()
    private let partner = UUID()
    private let subject = UUID()
    private let now = Date()

    private func answer(
        by userID: UUID, at date: Date, text: String? = "Hi", mediaAssetIDs: [UUID] = []
    ) -> DailyQuestionAnswerDetail {
        DailyQuestionAnswerDetail(
            answerUserID: userID, answerID: UUID(), answeredAt: date, isOwnAnswer: userID == me,
            canViewAnswer: true, textBody: text, selectedUserID: nil, mediaAssetIDs: mediaAssetIDs
        )
    }

    private func round(
        prompt: String, startsAt: Date, answers: [DailyQuestionAnswerDetail] = [],
        waiting: DailyChatRound.Waiting? = nil, match: PartnerChoiceMatch? = nil
    ) -> DailyChatRound {
        DailyChatRound(
            instanceID: UUID(), prompt: prompt, startsAt: startsAt, answers: answers,
            ownAnswerSeenByPartner: true, waiting: waiting, match: match
        )
    }

    private func message(
        by sender: UUID, secondsAgo: TimeInterval, body: String = "Hi", delivery: ThreadChatDelivery = .sent,
        configure: (inout ThreadChatMessage) -> Void = { _ in }
    ) -> ThreadChatMessage {
        var message = ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: subject, senderUserID: sender, body: body,
            createdAt: now.addingTimeInterval(-secondsAgo), clientOperationID: nil, delivery: delivery
        )
        configure(&message)
        return message
    }

    /// A chat with every kind of row, and every state of a message the menu tells apart.
    private func everyKindOfRow() -> ThreadChatProjection.Input {
        let days = everyKindOfDay()
        let recent = recentMessages()
        let gameDay = now.addingTimeInterval(-30 * 3_600)
        return ThreadChatProjection.Input(
            rounds: days.rounds,
            messages: olderMessages() + recent,
            currentUserID: me, partnerName: "Oda", youName: "You",
            partnerIsTyping: true,
            reactions: [
                .message(recent[9].id): [EmojiReaction(userID: me, emoji: "❤️")],
                .answer(days.reacted.answerID): [
                    EmojiReaction(userID: me, emoji: "😂"), EmojiReaction(userID: partner, emoji: "👍"),
                ],
            ],
            header: ThreadChatHeader(
                eyebrow: "Memory", title: "Cabin weekend", detail: nil, media: nil,
                notes: [ThreadChatNote(isOwn: true, body: "Mine"), ThreadChatNote(isOwn: false, body: "Theirs")]
            ),
            pendingAnswer: .init(
                instanceID: days.pending.instanceID,
                preview: DailySendingPreview(mediaKind: .voice, mediaData: Data([1]), text: "Rain")
            ),
            // Two in a row fold into a run, and one between messages stands alone.
            gameResults: [
                gameResult(at: gameDay), gameResult(at: gameDay.addingTimeInterval(60)),
                gameResult(at: now.addingTimeInterval(-72_000 + 90)),
            ]
        )
    }

    private func gameResult(at date: Date) -> GameChatResultCard {
        GameChatResultCard(
            reference: GameChatResultReference(source: .mindMeld(UUID()), finishedAt: date, key: UUID().uuidString),
            result: nil, isExpanded: false, loadState: .loading
        )
    }

    private struct Days {
        let rounds: [DailyChatRound]
        /// The day with a saved answer still sending.
        let pending: DailyChatRound
        /// An answer with reactions on it.
        let reacted: DailyQuestionAnswerDetail
    }

    /// Days with answers with and without text, a pick card, a question with no text, and a
    /// day still waiting.
    private func everyKindOfDay() -> Days {
        let day: TimeInterval = 86_400
        let own = answer(by: me, at: now.addingTimeInterval(-3 * day + 10), text: "Mine")
        let partnerText = answer(by: partner, at: now.addingTimeInterval(-3 * day + 20), text: "Theirs")
        let partnerMedia = answer(
            by: partner, at: now.addingTimeInterval(-3 * day + 30), text: nil, mediaAssetIDs: [UUID()])
        let ownMedia = answer(by: me, at: now.addingTimeInterval(-1.5 * day), text: nil, mediaAssetIDs: [UUID()])
        let noText = round(prompt: "", startsAt: now.addingTimeInterval(-2 * day), waiting: .partner)
        let rounds = [
            round(
                prompt: "What made you smile?", startsAt: now.addingTimeInterval(-3 * day),
                answers: [own, partnerText, partnerMedia], match: .bothPickedViewer
            ),
            noText,
            round(
                prompt: "A third day", startsAt: now.addingTimeInterval(-1.5 * day - 60),
                answers: [ownMedia], waiting: .partner
            ),
        ]
        return Days(rounds: rounds, pending: noText, reacted: partnerText)
    }

    private func olderMessages() -> [ThreadChatMessage] {
        [
            message(by: me, secondsAgo: 72_000),
            message(by: partner, secondsAgo: 71_940),
            message(by: me, secondsAgo: 71_880) { $0.deletedAt = $0.createdAt },
            message(by: partner, secondsAgo: 71_820) { $0.deletedAt = $0.createdAt },
            message(by: me, secondsAgo: 71_760, body: "") { $0.viewOnce = .unopened },
            message(by: me, secondsAgo: 71_700, body: "", delivery: .sending) { $0.viewOnce = .unopened },
            message(by: me, secondsAgo: 71_640, body: "") { $0.viewOnce = .opened },
            message(by: me, secondsAgo: 71_580, body: "") { $0.viewOnce = .expired },
            message(by: partner, secondsAgo: 71_520, body: "") { $0.viewOnce = .unopened },
            message(by: partner, secondsAgo: 71_460, body: "", delivery: .sending) { $0.viewOnce = .unopened },
            message(by: partner, secondsAgo: 71_400, body: "") { $0.viewOnce = .opened },
            message(by: me, secondsAgo: 71_340, body: "") {
                $0.call = ThreadChatCall(outcome: .missed, durationSeconds: nil)
            },
            message(by: partner, secondsAgo: 71_280, body: "") {
                $0.call = ThreadChatCall(outcome: .completed, durationSeconds: 60)
            },
            message(by: partner, secondsAgo: 71_220, body: "") {
                $0.talk = ThreadChatTalk(state: .asked, expiresAt: $0.createdAt.addingTimeInterval(7_200))
            },
            message(by: me, secondsAgo: 3_600, body: "Too old to edit"),
            message(by: partner, secondsAgo: 3_500, body: "From a while ago"),
        ]
    }

    /// Sent within the edit window, in every state the menu tells apart.
    private func recentMessages() -> [ThreadChatMessage] {
        func voice(_ transcript: String?) -> (inout ThreadChatMessage) -> Void {
            { $0.voice = ThreadChatVoice(mediaAssetID: UUID(), data: nil, durationMs: 1_000, transcript: transcript) }
        }
        return [
            message(by: me, secondsAgo: 240, body: "Just sent"),
            message(by: me, secondsAgo: 230, body: "Still sending", delivery: .sending),
            message(by: me, secondsAgo: 220, body: "Gave up", delivery: .failed),
            message(by: partner, secondsAgo: 210, body: "Their message"),
            message(by: partner, secondsAgo: 200, body: "Theirs, still sending", delivery: .sending),
            message(by: me, secondsAgo: 190, body: "", configure: voice("Hello")),
            message(by: me, secondsAgo: 180, body: "", configure: voice(nil)),
            message(by: partner, secondsAgo: 170, body: "", configure: voice("Hi back")),
            message(by: me, secondsAgo: 160, body: "  \n"),
            message(by: partner, secondsAgo: 150, body: "Reacted to"),
        ]
    }

    @Test func theMenuOffersWhatExyteChatsMenuDidOnEveryKindOfRow() throws {
        let input = everyKindOfRow()
        let projection = ThreadChatProjection.make(input: input)
        var offered = Set<[ThreadChatMenuAction]>()
        var kinds = Set<String>()
        for message in projection.exyteMessages {
            let row = try #require(projection.rowsByID[message.id])
            let old = ThreadChatMenuAction.menuItems(for: message)
            #expect(ThreadChatMenuAction.items(for: row, now: now) == old, "\(message.id)")
            offered.insert(old)
            kinds.insert(String(String(describing: row.kind).prefix { $0 != "(" }))
        }
        #expect(kinds == [
            "question", "answer", "pendingAnswer", "partnerChoiceMatch", "waiting", "message", "subjectHeader",
            "gameResult", "gameResultRun", "note", "typing",
        ])
        // The rows the menu tells apart are all there, so the loop above compares every branch.
        let everyAction = Set(offered.joined())
        #expect(everyAction.isSuperset(of: [.reply, .edit, .copy, .delete, .report, .saveToChat]))
        #expect(offered.contains([]))
        #expect(offered.contains([.copy]))
        #expect(offered.contains([.saveToChat, .delete]))
        #expect(offered.contains([.delete]))
        #expect(offered.contains([.report]))
        #expect(offered.contains([.reply, .edit, .copy, .delete]))
        #expect(offered.contains([.reply, .copy, .delete]))
        #expect(offered.contains([.copy, .delete]))
        #expect(offered.contains([.reply, .copy, .report]))
    }

    @Test func theEditWindowIsMeasuredToTheTimeTheMenuIsGiven() throws {
        let input = everyKindOfRow()
        let projection = ThreadChatProjection.make(input: input)
        let fresh = try #require(input.messages.first { $0.body == "Just sent" })
        let stale = try #require(input.messages.first { $0.body == "Too old to edit" })
        let freshRow = try #require(projection.rowsByID[ThreadChatProjection.rowID(for: fresh)])
        let staleRow = try #require(projection.rowsByID[ThreadChatProjection.rowID(for: stale)])

        #expect(ThreadChatMenuAction.items(for: freshRow, now: now).contains(.edit))
        #expect(!ThreadChatMenuAction.items(for: staleRow, now: now).contains(.edit))
        #expect(!ThreadChatMenuAction.items(for: freshRow, now: now.addingTimeInterval(600)).contains(.edit))
    }

    @Test func theListHoldsTheRowsExyteChatDidInTheDaysItSplitThemInto() throws {
        let calendar = Calendar.current
        let base = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
        func at(days: Int, hours: Int) -> Date {
            base.addingTimeInterval(TimeInterval(days * 86_400 + hours * 3_600))
        }
        let march = [
            answer(by: me, at: at(days: 0, hours: 2)),
            // Given on the third day, after the second day began.
            answer(by: partner, at: at(days: 2, hours: 1)),
        ]
        let october = [answer(by: me, at: at(days: 1, hours: 2)), answer(by: partner, at: at(days: 1, hours: 3))]
        let late = ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: subject, senderUserID: me, body: "Later",
            createdAt: at(days: 3, hours: 2), clientOperationID: nil, delivery: .sent
        )
        let projection = ThreadChatProjection.make(input: ThreadChatProjection.Input(
            rounds: [
                round(prompt: "March", startsAt: at(days: 0, hours: 1), answers: march),
                round(prompt: "October", startsAt: at(days: 1, hours: 1), answers: october),
            ],
            messages: [late], currentUserID: me, partnerName: "Oda", youName: "You"
        ))

        let ids = projection.exyteMessages.map(\.id)
        #expect(projection.rowIDs == ids)
        #expect(projection.sectionIDsOldestFirst == ids)

        var expected: [Date: [String]] = [:]
        for message in projection.exyteMessages {
            expected[calendar.startOfDay(for: message.createdAt), default: []].append(message.id)
        }
        #expect(projection.sections.map(\.day) == expected.keys.sorted(by: >))
        for section in projection.sections {
            let day = try #require(expected[section.day])
            #expect(section.items.map(\.id) == Array(day.reversed()))
        }
        // The late answer stays with its own day.
        let lateAnswerID = ThreadChatProjection.answerRowID(for: try #require(march.last).answerID)
        let firstDay = try #require(projection.sections.last)
        #expect(firstDay.day == base)
        #expect(firstDay.items.map(\.id).contains(lateAnswerID))
    }
}
