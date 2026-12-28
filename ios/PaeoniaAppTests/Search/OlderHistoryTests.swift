import Foundation
import Testing
@testable import PaeoniaApp

/// Search's archive of older messages: what it asks the server for, what it lets go, and what is left
/// of it after a purge. Every text here is synthetic.
struct OlderHistoryTests {
    private let owner = HistoryArchive.Owner(userID: UUID(), coupleID: UUID())
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("OlderHistoryTests-\(UUID().uuidString)", isDirectory: true)

    @Test func aSecondSearchAsksOnlyForWhatChanged() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MessageServer(count: 250)
        #expect(await read(server) == server.texts)
        #expect(await server.takeRequests() == Requests(whole: 3))

        // Nothing changed, so there is nothing to ask for, and the phone shows it without the server.
        #expect(await read(server) == server.texts)
        #expect(await server.takeRequests() == Requests())
        #expect(await archived(server) == server.texts)

        await server.write("written since")
        await server.edit(200, to: "edited")
        await server.takeBack(3)
        await server.remove(120)
        #expect(await read(server) == server.texts)
        #expect(await server.takeRequests() == Requests(named: 3, messages: 3))
        let kept = await archived(server)
        #expect(await kept == server.texts)
        #expect(!kept.contains("text 3") && !kept.contains("text 200") && !kept.contains("text 120"))
    }

    @Test func aLongChatIsReadInPartsWithoutAHole() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MessageServer(count: 500)
        #expect(await read(server, pages: 2).count == 200)
        for number in 0..<250 { await server.write("new \(number)") }
        // Two pages do not reach what the first search read, which leaves a gap for the next one.
        #expect(await read(server, pages: 2).count == 400)
        // The third passes what is known, fills the gap and goes on from there, two pages further.
        await server.write("newest")
        #expect(await read(server, pages: 4).count == 451)
        #expect(await read(server, pages: 4).count == 701)
        #expect(await read(server, pages: 4) == server.texts)

        // It was compared in parts, so the next search compares all of it once more, by name.
        await server.takeBack(499)
        _ = await server.takeRequests()
        #expect(await read(server, pages: 20) == server.texts)
        #expect(await server.takeRequests() == Requests(named: 8, messages: 1))
        #expect(await read(server, pages: 20) == server.texts)
        #expect(await server.takeRequests() == Requests())
    }

    @Test func anInterruptedReadKeepsWhatItHasAndAFailedOneChangesNothing() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MessageServer(count: 250)
        await server.fail(after: 2)
        #expect(await read(server).count == 200)
        await server.fail(after: 0)
        await server.takeBack(240)
        #expect(await read(server).contains("text 240"))
        await server.fail(after: nil)
        #expect(await read(server) == server.texts)
    }

    @Test func aMessageWithoutItsKeyIsAskedForAgainAndAViewOnceOneIsNotKept() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MessageServer(count: 20)
        await server.hold(back: 5)
        await server.sendOnce("seen once")
        #expect(await read(server) == server.texts.subtracting(["text 5", "seen once"]))
        // The key arrives. The server's copy of the message is the same as before.
        await server.hold(back: nil)
        #expect(await read(server) == server.texts.subtracting(["seen once"]))
    }

    @Test func theArchiveIsSealedAndOpensOnlyForItsOwnCouple() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MessageServer(count: 20)
        _ = await read(server)
        let files = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { !$0.hasDirectoryPath }
        #expect(!files.isEmpty)
        for file in files {
            #expect(try !Data(contentsOf: file).contains(Data("text 7".utf8)))
            #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
        #expect(await archived(server, for: .init(userID: owner.userID, coupleID: UUID())).isEmpty)
        // It could not be opened, so it is gone.
        #expect(await archived(server).isEmpty)
    }

    @Test func aPurgeDeletesTheArchiveAndARunningReadWritesNothingAfterIt() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = HistoryArchive(directoryURL: directory)
        let server = MessageServer(count: 250)
        _ = await read(server, in: archive)
        #expect(await archived(server, in: archive).count == 250)

        let before = await archive.purgeCount()
        await archive.clearAll()
        #expect(await archived(server, in: archive).isEmpty)
        #expect(await read(server, in: archive, unlessPurgedSince: before).count == 250)
        #expect(await archived(server, in: archive).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func aChatThatIsGoneLeavesTheArchive() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = HistoryArchive(directoryURL: directory)
        let server = MessageServer(count: 20)
        _ = await read(server, in: archive)
        var start = await start(server, for: owner)
        start.coupleChat = nil
        // The phone does not know its chats yet, which says nothing about this one.
        start.knowsChats = false
        #expect(await OlderHistoryReader.archived(from: start, in: archive).messages.isEmpty)
        #expect(await archived(server, in: archive).count == 20)
        start.knowsChats = true
        _ = await OlderHistoryReader.archived(from: start, in: archive)
        #expect(await archived(server, in: archive).isEmpty)
    }

    /// A phone that is seldom used can find more changed chats than one search may read.
    @Test func aTakenBackMessageDoesNotWaitBehindChatsThePhoneNeverRead() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = MessageServer(count: 5)
        let archive = HistoryArchive(directoryURL: directory)
        #expect(await read(others: [old], pages: 2, in: archive).contains("text 3"))

        await old.takeBack(3)
        let unread = (0..<4).map { _ in MessageServer(count: 1) }
        let found = await read(others: unread + [old], pages: 2, in: archive)
        #expect(!found.contains("text 3") && found.contains("text 4"))
        // The others still get no more than one search may read.
        var asked = 0
        for server in unread where await server.takeRequests() != Requests() { asked += 1 }
        #expect(asked == 2)
    }

    // MARK: - Fixtures

    /// The texts a search has once the read of `servers` ended, newest chat first.
    private func read(others servers: [MessageServer], pages: Int, in archive: HistoryArchive) async -> Set<String> {
        var reader = OlderHistoryReader(
            chats: MessageServers(all: servers), daily: RecordingDailyChallengeReadGateway(rows: []), mail: NoMail(),
            storyChain: UnavailableGamesGateway(), topic: { _ in throw URLError(.badURL) }, readAgain: { _ in },
            archive: archive
        )
        reader.otherChatPages = pages
        var start = OlderHistoryStart(owner: owner)
        start.knowsChats = true
        for server in servers {
            start.otherChats.append(.init(
                threadID: server.threadID, subject: .question(server.threadID), updatedAt: await server.updatedAt
            ))
        }
        for await _ in reader.read(from: start, unlessPurgedSince: await archive.purgeCount()) {}
        return Set(await OlderHistoryReader.archived(from: start, in: archive).messages.values.joined().map(\.body))
    }

    private func start(_ server: MessageServer, for owner: HistoryArchive.Owner) async -> OlderHistoryStart {
        var start = OlderHistoryStart(owner: owner)
        start.knowsChats = true
        start.coupleChat = .init(threadID: server.threadID, subject: .couple, updatedAt: await server.updatedAt)
        return start
    }

    /// The texts a search has once the read ended.
    private func read(
        _ server: MessageServer, pages: Int = 50, in archive: HistoryArchive? = nil,
        unlessPurgedSince purgeCount: Int? = nil
    ) async -> Set<String> {
        let archive = archive ?? HistoryArchive(directoryURL: directory)
        var reader = OlderHistoryReader(
            chats: server, daily: RecordingDailyChallengeReadGateway(rows: []), mail: NoMail(),
            storyChain: UnavailableGamesGateway(), topic: { _ in throw URLError(.badURL) }, readAgain: { _ in },
            archive: archive
        )
        reader.coupleChatPages = pages
        let purges = await archive.purgeCount()
        let start = await start(server, for: owner)
        var latest = await OlderHistoryReader.archived(from: start, in: archive)
        for await history in reader.read(from: start, unlessPurgedSince: purgeCount ?? purges) { latest = history }
        return texts(latest)
    }

    private func archived(
        _ server: MessageServer, for other: HistoryArchive.Owner? = nil, in archive: HistoryArchive? = nil
    ) async -> Set<String> {
        let archive = archive ?? HistoryArchive(directoryURL: directory)
        return texts(await OlderHistoryReader.archived(from: await start(server, for: other ?? owner), in: archive))
    }

    private func texts(_ history: OlderHistory) -> Set<String> {
        Set((history.messages[ThreadChatSubject.coupleChatID] ?? []).map(\.body))
    }
}

private struct NoMail: TestMailGateway {}

private struct Requests: Equatable {
    var whole = 0
    var named = 0
    /// Messages asked for by id.
    var messages = 0
}

/// Several chats, each with its own messages.
private actor MessageServers: ThreadChatGateway {
    private let all: [MessageServer]

    init(all: [MessageServer]) {
        self.all = all
    }

    private func server(_ threadID: UUID) throws -> MessageServer {
        guard let server = all.first(where: { $0.threadID == threadID }) else {
            throw ThreadChatServiceError.unavailable
        }
        return server
    }

    func loadNamedPage(
        threadID: UUID, subject: ThreadChatSubject, before: ThreadChatMessageCursor?, isWhole: Bool
    ) async throws -> ThreadChatNamedPage {
        try await server(threadID).loadNamedPage(
            threadID: threadID, subject: subject, before: before, isWhole: isWhole
        )
    }

    func loadNamedMessages(
        _ ids: [UUID], threadID: UUID, subject: ThreadChatSubject
    ) async throws -> [ThreadChatNamedMessage] {
        try await server(threadID).loadNamedMessages(ids, threadID: threadID, subject: subject)
    }

    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage {
        throw ThreadChatServiceError.unavailable
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) throws -> ThreadChatMessagePage {
        throw ThreadChatServiceError.unavailable
    }

    func createThreadWithMessage(
        _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }

    func sendMessage(
        threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }
}

/// Stands in for `threads:get_thread_messages`.
private actor MessageServer: ThreadChatGateway {
    nonisolated let threadID = UUID()
    private var messages: [ThreadChatNamedMessage]
    private var changes: Int
    private var requests = Requests()
    private var requestsLeft: Int?
    private var withoutKey: UUID?

    init(count: Int) {
        let thread = threadID
        messages = (0..<count).map { Self.message("text \($0)", number: $0, thread: thread) }
        changes = count
    }

    var updatedAt: Date { Date(timeIntervalSince1970: Double(changes)) }
    var texts: Set<String> { Set(messages.compactMap { $0.message }.filter { !$0.isDeleted }.map(\.body)) }

    func takeRequests() -> Requests {
        defer { requests = Requests() }
        return requests
    }

    func write(_ text: String) { add(Self.message(text, number: changes, thread: threadID)) }

    func sendOnce(_ text: String) {
        var sent = Self.message(text, number: changes, thread: threadID).message
        sent?.viewOnce = .unopened
        add(ThreadChatNamedMessage(
            name: .init(id: sent?.id ?? UUID(), digest: "\(changes)"), createdAt: sent?.createdAt ?? .now, message: sent
        ))
    }

    func edit(_ index: Int, to text: String) {
        change(index) { old in
            ThreadChatMessage(
                id: old.id, threadID: old.threadID, subjectID: old.subjectID, senderUserID: old.senderUserID,
                body: text, createdAt: old.createdAt, clientOperationID: nil, delivery: .sent
            )
        }
    }

    func takeBack(_ index: Int) {
        change(index) { old in
            ThreadChatMessage(
                id: old.id, threadID: old.threadID, subjectID: old.subjectID, senderUserID: old.senderUserID,
                body: "", createdAt: old.createdAt, clientOperationID: nil, delivery: .sent, deletedAt: .now
            )
        }
    }

    func remove(_ index: Int) {
        messages.remove(at: index)
        changes += 1
    }

    /// This message comes without the key that opens it. The server does not know.
    func hold(back index: Int?) { withoutKey = index.map { messages[$0].name.id } }

    func fail(after count: Int?) { requestsLeft = count }

    private func add(_ message: ThreadChatNamedMessage) {
        messages.append(message)
        changes += 1
    }

    private func change(_ index: Int, _ change: (ThreadChatMessage) -> ThreadChatMessage) {
        changes += 1
        let old = messages[index]
        messages[index] = ThreadChatNamedMessage(
            name: .init(id: old.name.id, digest: "\(changes)"),
            createdAt: old.createdAt, message: old.message.map(change)
        )
    }

    private static func message(_ text: String, number: Int, thread: UUID) -> ThreadChatNamedMessage {
        let id = UUID()
        // Two messages share each moment, so the order also takes the id.
        let date = Date(timeIntervalSince1970: Double(number / 2))
        return ThreadChatNamedMessage(
            name: .init(id: id, digest: "\(number)"), createdAt: date,
            message: ThreadChatMessage(
                id: id, threadID: thread, subjectID: ThreadChatSubject.coupleChatID, senderUserID: UUID(), body: text,
                createdAt: date, clientOperationID: nil, delivery: .sent
            )
        )
    }

    private func answer() throws {
        guard let left = requestsLeft else { return }
        guard left > 0 else { throw ThreadChatServiceError.unavailable }
        requestsLeft = left - 1
    }

    private func sent(_ message: ThreadChatNamedMessage) -> ThreadChatNamedMessage {
        guard message.name.id == withoutKey else { return message }
        return ThreadChatNamedMessage(
            name: message.name, createdAt: message.createdAt, message: message.message?.withoutHistoryContent
        )
    }

    func loadNamedPage(
        threadID _: UUID, subject _: ThreadChatSubject, before: ThreadChatMessageCursor?, isWhole: Bool
    ) throws -> ThreadChatNamedPage {
        try answer()
        if isWhole { requests.whole += 1 } else { requests.named += 1 }
        let earlier = messages.filter { message in before.map { message.cursor < $0 } ?? true }
            .sorted { $0.cursor < $1.cursor }
        let page = Array(earlier.suffix(100))
        return ThreadChatNamedPage(
            names: page.map(\.name), messages: isWhole ? page.map(sent) : [], hasMore: earlier.count > page.count
        )
    }

    func loadNamedMessages(
        _ ids: [UUID], threadID _: UUID, subject _: ThreadChatSubject
    ) throws -> [ThreadChatNamedMessage] {
        try answer()
        requests.messages += ids.count
        return messages.filter { ids.contains($0.name.id) }.map(sent)
    }

    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage {
        throw ThreadChatServiceError.unavailable
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) throws -> ThreadChatMessagePage {
        throw ThreadChatServiceError.unavailable
    }

    func createThreadWithMessage(
        _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }

    func sendMessage(
        threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }
}
