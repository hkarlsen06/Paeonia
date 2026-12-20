import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@Suite("PerfBench Wave 3: Chat, Topics & Search")
struct Wave3ChatTopicsSearchBenchmarks {
    /// B3.1: `ThreadChatViewModel.ownReaction(to:)` called for 25 visible cells on a 1,000-message chat.
    @Test @MainActor func b3_1_threadChatOwnReactionPerCell() async throws {
        let owner = PerfBench.deterministicUUID(80_000)
        let partner = PerfBench.deterministicUUID(80_001)
        let couple = PerfBench.deterministicUUID(80_002)
        let threadID = PerfBench.deterministicUUID(80_003)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        let cache = InMemoryThreadChatCache()
        var messages: [ThreadChatMessage] = []
        messages.reserveCapacity(1_000)
        for i in 0..<1_000 {
            let reactions: [EmojiReaction] = i.isMultiple(of: 5)
                ? [EmojiReaction(userID: owner, emoji: "❤️")]
                : []
            messages.append(
                ThreadChatMessage(
                    id: PerfBench.deterministicUUID(81_000 + i),
                    threadID: threadID,
                    subjectID: ThreadChatSubject.couple.id,
                    senderUserID: i.isMultiple(of: 2) ? owner : partner,
                    body: "Message number \(i)",
                    createdAt: baseDate.addingTimeInterval(Double(i * 30)),
                    clientOperationID: nil,
                    delivery: .sent,
                    reactions: reactions
                )
            )
        }
        await cache.saveMessages(messages, ownerUserID: owner, subjectID: ThreadChatSubject.couple.id)

        let lastMessageID = try #require(messages.last?.id)
        let gateway = ChatTestGateway(threadID: threadID, messageID: lastMessageID)
        await gateway.setRemote(summaries: [], messages: messages)
        let service = ThreadChatService(
            gateway: gateway,
            cache: cache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let viewModel = ThreadChatViewModel(
            subject: .couple,
            coupleID: couple,
            participants: DailyChallengeParticipants(
                currentUserID: owner,
                partnerUserID: partner,
                partnerDisplayName: "Alex"
            ),
            service: service
        )
        await viewModel.load()
        #expect(viewModel.messages.count == 1_000)
        let visibleIDs = Array(viewModel.messages.suffix(25)).map { ThreadChatItemID.message($0.id) }

        PerfBench.measureSync("B3.1_ThreadChat_ownReaction_25Cells_1000Msgs", warmup: 2, iterations: 15) {
            for item in visibleIDs {
                _ = viewModel.ownReaction(to: item)
            }
        }
    }

    /// B3.2: `ThreadChatListController.update` toggling 1 typing/reaction row in a 200-row chat.
    /// Measures both wall-clock ms AND exact `cellForRowAt` rebuild count!
    @Test @MainActor func b3_2_threadChatListControllerIncrementalUpdate() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let controller = ThreadChatListController()
        let table = controller.tableView
        var cellBuilds = 0
        controller.rowConfiguration = { id in
            cellBuilds += 1
            var config = UIListContentConfiguration.cell()
            config.text = id
            return config
        }
        table.rowHeight = 52
        table.estimatedRowHeight = 52
        table.frame = window.bounds
        window.addSubview(table)

        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_000_000))
        let baseItems = (0..<200).map { ThreadChatListItem(id: "row-\($0)", version: 1) }
        controller.update(sections: [ThreadChatListSection(day: day, items: baseItems)], scrollRequest: nil, bottomInset: 0)
        table.layoutIfNeeded()
        await Task.yield()
        try await Task.sleep(for: .milliseconds(30))

        cellBuilds = 0
        var version = 2
        let typingItem = ThreadChatListItem(id: "typing", version: 1)
        await PerfBench.measureMainActorAsync(
            "B3.2_ThreadChatList_10SingleRowToggles_200Rows",
            warmup: 1,
            iterations: 5
        ) {
            for step in 0..<10 {
                version += 1
                var updated = baseItems
                if step.isMultiple(of: 2) {
                    updated.insert(typingItem, at: 0)
                } else {
                    updated[0] = ThreadChatListItem(id: "row-0", version: version)
                }
                controller.update(sections: [ThreadChatListSection(day: day, items: updated)], scrollRequest: nil, bottomInset: 0)
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        PerfBench.emitMetric("B3.2_ThreadChatList_CellRebuildCount", value: Double(cellBuilds), detail: "totalCellBuilds=\(cellBuilds) across 60 updates")
    }

    /// B3.3: `ThreadChatLinkedText.attributed(_:)` on 100 realistic messages (85 plain, 10 URLs, 5 phones).
    @Test @MainActor func b3_3_threadChatLinkedText() {
        var samples: [String] = []
        samples.reserveCapacity(100)
        for i in 0..<100 {
            if i % 20 == 0 {
                samples.append("Ring meg på +47 912 34 5\(String(format: "%02d", i)) når du er fremme")
            } else if i % 10 == 3 {
                samples.append("Se på denne linken https://paeonia.no/places/\(i) for helgen!")
            } else {
                samples.append("Helt vanlig melding nummer \(i) uten lenke men med litt tekst om middag og kaffe ❤️")
            }
        }

        var run = 0
        PerfBench.measureSync("B3.3_ThreadChatLinkedText_100UncachedMsgs", warmup: 1, iterations: 9) {
            run += 1
            for (idx, sample) in samples.enumerated() {
                let text = "\(sample) (\(run)-\(idx))"
                _ = ThreadChatLinkedText.attributed(text)
            }
        }
    }

    /// B3.4: `ThreadChatProjection.make(input:)` on 1,000 messages.
    @Test @MainActor func b3_4_threadChatProjection1000Messages() {
        let owner = PerfBench.deterministicUUID(83_000)
        let partner = PerfBench.deterministicUUID(83_001)
        let couple = PerfBench.deterministicUUID(83_002)
        let threadID = PerfBench.deterministicUUID(83_003)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var messages: [ThreadChatMessage] = []
        messages.reserveCapacity(1_000)
        for i in 0..<1_000 {
            messages.append(
                ThreadChatMessage(
                    id: PerfBench.deterministicUUID(84_000 + i),
                    threadID: threadID,
                    subjectID: couple,
                    senderUserID: i.isMultiple(of: 2) ? owner : partner,
                    body: "Projection message \(i) with some text",
                    createdAt: baseDate.addingTimeInterval(Double(i * 120)),
                    clientOperationID: nil,
                    delivery: .sent
                )
            )
        }
        let input = ThreadChatProjection.Input(
            rounds: [],
            messages: messages,
            currentUserID: owner,
            partnerName: "Alex",
            youName: "You",
            partnerIsTyping: true,
            partnerLastReadMessageID: messages.last?.id
        )

        PerfBench.measureSync("B3.4_ThreadChatProjection_1000Msgs", warmup: 2, iterations: 11) {
            let projection = ThreadChatProjection.make(input: input)
            #expect(projection.rowsByID.count >= 1_000)
        }
    }

    /// B3.5: `TopicQuestionItem.items(from:)` on 150 questions × 300 answer details (O(Q × A) bug).
    @Test func b3_5_topicQuestionItemsQuadratic() throws {
        let couple = PerfBench.deterministicUUID(86_000)
        let collection = PerfBench.deterministicUUID(86_001)
        let version = PerfBench.deterministicUUID(86_002)
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var questionsJSON: [String] = []
        var detailsJSON: [String] = []
        let iso = PaeoniaConvexClient.formatISO8601(baseDate)
        for i in 0..<150 {
            let qID = PerfBench.deterministicUUID(87_000 + i)
            let dayID = PerfBench.deterministicUUID(88_000 + i)
            let instID = TopicInstanceID.make(coupleID: couple, questionID: qID)
            let ownAnsID = PerfBench.deterministicUUID(89_000 + i * 2)
            let partnerAnsID = PerfBench.deterministicUUID(89_000 + i * 2 + 1)
            questionsJSON.append("""
            {"question_id":"\(qID)","question_key":"q_\(i)","question_version_id":"\(version)",
             "sort_order":\(i),"prompt_en":"Prompt \(i)?","short_prompt_en":"Short \(i)",
             "prompt_nb":"Spørsmål \(i)?","short_prompt_nb":"Kort \(i)",
             "answer_kinds":["text"],"is_skipped":false,
             "row":{"couple_day_id":"\(dayID)","couple_id":"\(couple)","local_date":"2026-06-01",
                    "starts_at":"\(iso)","ends_at":"\(iso)","instance_id":"\(instID)",
                    "instance_status":"active","question_id":"\(qID)","question_version_id":"\(version)",
                    "question_key":"q_\(i)","prompt_en":"Prompt \(i)?","short_prompt_en":"Short \(i)",
                    "prompt_nb":"Spørsmål \(i)?","short_prompt_nb":"Kort \(i)",
                    "answer_kinds":["text"],"own_answer_id":"\(ownAnsID)","own_answered_at":"\(iso)",
                    "partner_answer_id":"\(partnerAnsID)","partner_answered_at":"\(iso)",
                    "can_view_partner_answer":true,"is_current_day":false,"topic_key":"travel","chat_available":true}}
            """)
            detailsJSON.append("""
            {"couple_day_id":"\(dayID)","instance_id":"\(instID)","answer_user_id":"\(PerfBench.deterministicUUID(86_010))",
             "answer_id":"\(ownAnsID)","answered_at":"\(iso)","is_own_answer":true,"can_view_answer":true,
             "text_body":"Own answer \(i)","media_asset_ids":[]}
            """)
            detailsJSON.append("""
            {"couple_day_id":"\(dayID)","instance_id":"\(instID)","answer_user_id":"\(PerfBench.deterministicUUID(86_011))",
             "answer_id":"\(partnerAnsID)","answered_at":"\(iso)","is_own_answer":false,"can_view_answer":true,
             "text_body":"Partner answer \(i)","media_asset_ids":[]}
            """)
        }
        let json = """
        {"topic":{"topic_key":"travel","collection_id":"\(collection)","sort_order":1,"private":false,
                  "title_en":"Travel","subtitle_en":"Places","title_nb":"Reiser","subtitle_nb":"Steder",
                  "total_count":150,"together_count":150,"for_you_count":0,"waiting_for_partner_count":0},
         "questions":[\(questionsJSON.joined(separator: ","))],
         "answer_details":[\(detailsJSON.joined(separator: ","))]}
        """
        let detail = try PaeoniaConvexClient.decoder.decode(RemoteTopicDetail.self, from: Data(json.utf8))

        PerfBench.measureSync("B3.5_TopicQuestionItem_150Q_300Answers", warmup: 2, iterations: 11) {
            let items = TopicQuestionItem.items(from: detail, coupleID: couple, locale: Locale(identifier: "en"))
            #expect(items.count == 150)
        }
    }

    /// B3.6: `SearchLocalContentLoader.load` + `LocalContentSearch.search` main-thread CPU & speed.
    @Test @MainActor func b3_6_searchLocalContentLoaderAndSearch() async throws {
        let owner = PerfBench.deterministicUUID(90_000)
        let partner = PerfBench.deterministicUUID(90_001)
        let couple = PerfBench.deterministicUUID(90_002)
        let chatCache = InMemoryThreadChatCache()
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var summaries: [ThreadChatSummary] = []
        var memories: [MemoryRecord] = []
        for t in 0..<30 {
            let memID = PerfBench.deterministicUUID(91_000 + t)
            let threadID = PerfBench.deterministicUUID(92_000 + t)
            var msgs: [ThreadChatMessage] = []
            for m in 0..<50 {
                msgs.append(
                    ThreadChatMessage(
                        id: PerfBench.deterministicUUID(93_000 + t * 100 + m),
                        threadID: threadID,
                        subjectID: memID,
                        senderUserID: m.isMultiple(of: 2) ? owner : partner,
                        body: m == 25 ? "Summer cabin trip with aurora lights \(t)" : "Regular chat line \(t)-\(m) talking about groceries and coffee.",
                        createdAt: baseDate.addingTimeInterval(Double(m * 60)),
                        clientOperationID: nil,
                        delivery: .sent
                    )
                )
            }
            await chatCache.saveMessages(msgs, ownerUserID: owner, subjectID: memID)
            guard let last = msgs.last else { continue }
            summaries.append(
                ThreadChatSummary(
                    threadID: threadID,
                    coupleID: couple,
                    subject: .memory(memID),
                    createdAt: baseDate,
                    updatedAt: last.createdAt,
                    lastMessageID: last.id,
                    lastMessageAt: last.createdAt,
                    lastMessageSenderUserID: last.senderUserID,
                    lastMessageBody: last.body,
                    isPrivateTopic: false
                )
            )
            let snap = MemorySnapshot(
                ownerUserID: owner, memoryID: memID, coupleID: couple, title: "Memory \(t)",
                memoryDate: "2026-06-\(String(format: "%02d", (t % 28) + 1))",
                place: nil, createdByUserID: owner, lastEditedByUserID: owner, revision: 1,
                moderationStatus: .visible, deletedAt: nil, createdAt: baseDate, updatedAt: baseDate,
                syncUpdatedAt: baseDate, ownNote: nil, partnerNote: nil, visibleMemoryMediaIDs: [],
                visibleMediaAssetIDs: [], media: [], threadID: threadID, visitID: nil
            )
            memories.append(MemoryRecord(snapshot: snap, localUpdatedAt: baseDate))
        }
        await chatCache.saveSummaries(summaries, ownerUserID: owner)

        let dir = PerfBench.tempDirectory("SearchTopics")
        defer { try? FileManager.default.removeItem(at: dir) }
        let chatService = ThreadChatService(
            gateway: ChatTestGateway(threadID: PerfBench.deterministicUUID(92_000), messageID: PerfBench.deterministicUUID(93_000)),
            cache: chatCache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let loader = SearchLocalContentLoader(
            chatService: chatService,
            snapshotCache: InMemoryDailyChallengeSnapshotCache(),
            topicsCache: FileTopicsCache(directoryURL: dir),
            storyChainCache: InMemoryStoryChainCache()
        )

        var loadedContent = SearchLocalContent()
        await PerfBench.measureMainActorAsync("B3.6a_SearchLocalContentLoader_30Chats_1500Msgs", warmup: 1, iterations: 5) {
            loadedContent = await loader.load(
                ownerUserID: owner,
                coupleID: couple,
                memories: memories,
                stories: [],
                locale: Locale(identifier: "en")
            )
            #expect(loadedContent.chats.count == 30)
        }

        PerfBench.measureSync("B3.6b_LocalContentSearch_1500Msgs", warmup: 2, iterations: 11) {
            let results = LocalContentSearch.search(SearchQuery("aurora"), in: loadedContent)
            #expect(!results.isEmpty)
        }
    }
}
