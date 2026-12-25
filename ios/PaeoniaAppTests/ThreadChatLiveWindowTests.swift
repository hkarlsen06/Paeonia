import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The live chat reads small results and must still deliver what the whole page would be.
struct ThreadChatLiveWindowTests {
    @Test(arguments: 1...40)
    func randomChangesEndInTheServersPage(seed: UInt64) async throws {
        var random = CallSeededRandom(seed: seed)
        let server = ChatServer()
        for _ in 0..<Int.random(in: 0...70, using: &random) { server.send(using: &random) }
        let pages = LockedBox<[[String]]>([])
        let running = follow(server, into: pages)
        defer { running.cancel() }

        for _ in 0..<40 {
            server.change(using: &random)
            if Int.random(in: 0..<10, using: &random) < 7 { server.publish() }
            if Bool.random(using: &random) { server.answerReads() }
            for _ in 0..<Int.random(in: 0...4, using: &random) { await Task.yield() }
        }
        server.reconnect()
        let whole = server.wholePage
        #expect(await waitUntil {
            server.publish()
            server.answerReads()
            return pages.value.last == whole
        })

        #expect(server.hadInOrder(pages.value))
    }

    @Test func aNewMessageNeedsNoSecondRead() async {
        var random = CallSeededRandom(seed: 1)
        let server = ChatServer()
        for _ in 0..<60 { server.send(using: &random) }
        let pages = LockedBox<[[String]]>([])
        let running = follow(server, into: pages)
        defer { running.cancel() }
        #expect(await waitUntil {
            server.publish()
            server.answerReads()
            return pages.value.last == server.wholePage
        })
        let reads = server.readCount

        server.send(using: &random)
        server.publish()

        #expect(await waitUntil { pages.value.last == server.wholePage })
        #expect(server.readCount == reads)
    }

    /// One moment of overload must not move every open chat to the heavier query.
    @Test func onlyASecondUnexplainedErrorInARowStartsTheWholePage() async {
        var random = CallSeededRandom(seed: 2)
        let server = ChatServer()
        for _ in 0..<3 { server.send(using: &random) }
        let pages = LockedBox<[[String]]>([])
        let running = follow(server, into: pages, backoff: LiveBackoff(base: .milliseconds(1), cap: .milliseconds(1)))
        defer { running.cancel() }
        func showsNewest() async -> Bool {
            await waitUntil {
                server.answerReads()
                return pages.value.last == server.wholePage
            }
        }
        #expect(await showsNewest())

        for _ in 0..<3 {
            server.send(using: &random)
            server.fail(with: PaeoniaConvexError.server(code: nil, message: "[Request ID: 1] Server Error"))
            #expect(await showsNewest())
        }
        #expect(server.wholePageSubscriptions == 0)

        server.rollBackHidingErrors()
        server.send(using: &random)
        server.publish()
        #expect(await showsNewest())
        #expect(server.wholePageSubscriptions == 1)
    }

    /// A pause can end while a result that starts the next read is still waiting to be handled.
    @Test func aPauseThatIsOverDoesNotStartASecondRead() throws {
        let result = Data(#"{"messages":[],"has_more":false,"window":["a:1"]}"#.utf8)
        let nothingNew = Data(#"{"messages":[],"has_more":false}"#.utf8)
        var state = ThreadChatLiveWindowTransport.State()
        var pauses: [UUID] = []
        func startReading() throws {
            state.asked = try #require(state.namesToRead)
            state.reading = .inFlight(Task {})
        }
        func readInVain() throws {
            try startReading()
            try state.keep(nothingNew) { id, _ in
                pauses.append(id)
                return Task {}
            }
        }
        try state.receive(result)
        try readInVain()
        try state.receive(result)
        try startReading()
        state.endPause(pauses[0])
        #expect(state.namesToRead == nil)

        state.reading = .idle
        try readInVain()
        state.endPause(pauses[0])
        #expect(state.namesToRead == nil)
        state.endPause(pauses[1])
        #expect(state.namesToRead == ["a:1"])
    }

    /// Only a refusal starts the whole page. Any other error is the live query service's to handle.
    @Test(arguments: [
        PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode, message: "access refused"),
        .server(code: nil, message: "Server Error\nFunction execution timed out (maximum duration: 1s)")
    ])
    func anotherErrorEndsTheLivePage(error: PaeoniaConvexError) async throws {
        let server = ChatServer()
        let transport = ThreadChatLiveWindowTransport(base: server)
        let events = transport.updates(path: "threads:get_thread_messages", args: ["p_limit": "50.0"])
        var iterator = events.makeAsyncIterator()
        #expect(try await iterator.next() != nil)
        server.fail(with: error)
        await #expect(throws: error) { try await iterator.next() }
        #expect(server.wholePageSubscriptions == 0)
    }

    /// The first load asks for the live chat's arguments, which a server from before them refuses.
    @Test func theFirstPageStillLoadsFromAnOlderServer() async throws {
        let host = "\(UUID().encryptionID).invalid"
        let asked = LockedBox<[Int?]>([])
        MediaStubURLProtocol.register(host: host) { request in
            let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any]
            let newest = (body?["args"] as? [String: Any])?["p_newest"] as? Int
            asked.mutate { $0.append(newest) }
            return Data((newest == nil
                ? #"{"status":"success","value":{"messages":[],"has_more":false}}"#
                : #"{"status":"error","errorMessage":"Server Error"}"#).utf8)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        let encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        let pair = EncryptionFixture.Pair()
        encryption.install(pair.session(for: pair.alice))
        defer {
            session.invalidateAndCancel()
            MediaStubURLProtocol.register(host: host) { _ in nil }
            try? encryption.purge()
        }
        let url = try #require(URL(string: "https://\(host)"))
        let gateway = LiveThreadChatGateway(
            client: PaeoniaConvexClient(deploymentURL: url, session: session, encryption: encryption) { nil },
            isSignedIn: { true }
        )

        let newest = try await gateway.loadMessages(threadID: UUID(), subjectID: UUID(), before: nil)
        #expect(newest.messages.isEmpty)
        #expect(asked.value == [ThreadChatMessage.pageSize, nil])

        let cursor = ThreadChatMessageCursor(createdAt: .now, messageID: UUID())
        _ = try await gateway.loadMessages(threadID: UUID(), subjectID: UUID(), before: cursor)
        #expect(asked.value == [ThreadChatMessage.pageSize, nil, nil])
    }

    /// Collects each page as its rows' JSON, in order, with whether older messages remain.
    private func follow(
        _ server: ChatServer, into pages: LockedBox<[[String]]>, backoff: LiveBackoff = .standard
    ) -> Task<Void, Never> {
        Task {
            let transport = ThreadChatLiveWindowTransport(base: server, backoff: backoff)
            do {
                let args = ["p_limit": "50.0"]
                for try await event in transport.updates(path: "threads:get_thread_messages", args: args) {
                    guard case let .value(data) = event else { continue }
                    let page = try ChatServer.Page.read(data)
                    pages.mutate { $0.append(page.names) }
                }
            } catch {
                Issue.record("The live page ended: \(error)")
            }
        }
    }
}

/// Stands in for `threads:get_thread_messages` and the socket in front of it. Every change gives a
/// message a new digest.
private final class ChatServer: LiveQueryTransport, @unchecked Sendable {
    typealias Results = AsyncThrowingStream<LiveTransportEvent, any Error>

    struct Message: Codable {
        let messageId: String
        let createdAt: Int
        var body: String
        var digest: String
        var name: String { messageId + ":" + digest }
    }

    struct Page: Codable {
        var messages: [Message]
        var hasMore: Bool
        var window: [String]?

        static func read(_ data: Data) throws -> Page {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Page.self, from: data)
        }

        /// Every message with what it says, to compare two pages by.
        var names: [String] { messages.map { "\($0.name) \($0.body)" } + [String(hasMore)] }
    }

    private let lock = NSRecursiveLock()
    private var messages: [Message] = []
    private var version = 0
    private var clock = 0
    private var isOnline = true
    /// False after a rollback to a server that sends only whole pages.
    private var knowsWindow = true
    private var hidesErrors = false
    private var live: (updates: Results.Continuation, isWhole: Bool)?
    private var wholeSubscriptions = 0
    /// The waiting reads. One without ids is for the whole page.
    private var reads: [(ids: [String]?, reply: Results.Continuation)] = []
    private var asked = 0
    /// When the chat had each page. An emptied chat looks the same every time.
    private var moments: [[String]: [Int]] = [:]

    init() {
        note()
    }

    var readCount: Int { lock.withLock { asked } }
    var wholePageSubscriptions: Int { lock.withLock { wholeSubscriptions } }
    var wholePage: [String] { lock.withLock { page.names } }

    /// Whether each page was the server's at some moment, and none goes back in time.
    func hadInOrder(_ pages: [[String]]) -> Bool {
        lock.withLock {
            var latest = 0
            return pages.allSatisfy { page in
                guard let moment = moments[page]?.first(where: { $0 >= latest }) else { return false }
                latest = moment
                return true
            }
        }
    }

    func updates(path _: String, args: [String: String]) -> Results {
        lock.withLock {
            let (results, continuation) = Results.makeStream()
            if let ids = args["p_message_ids"] {
                asked += 1
                reads.append(((try? JSONDecoder().decode([String].self, from: Data(ids.utf8))) ?? [], continuation))
            } else if args["p_newest"] == args["p_limit"] {
                asked += 1
                reads.append((nil, continuation))
            } else {
                let isWhole = args["p_newest"] == nil
                if isWhole { wholeSubscriptions += 1 }
                live = (continuation, isWhole)
                publish()
            }
            return results
        }
    }

    func publish() {
        lock.withLock {
            guard isOnline, let live else { return }
            guard !live.isWhole else { return yield(page, to: live.updates) }
            guard knowsWindow else { return live.updates.finish(throwing: refusal) }
            var result = page
            result.window = result.messages.map(\.name)
            result.messages = result.messages.suffix(ThreadChatLiveWindow.newestCount)
            yield(result, to: live.updates)
        }
    }

    /// Answers the waiting reads with the messages as they are now, which can be newer than asked for.
    func answerReads() {
        lock.withLock {
            guard isOnline else { return }
            for read in reads {
                guard knowsWindow else {
                    read.reply.finish(throwing: refusal)
                    continue
                }
                guard let ids = read.ids else {
                    yield(page, to: read.reply)
                    continue
                }
                yield(Page(messages: messages.filter { ids.contains($0.messageId) }, hasMore: false), to: read.reply)
            }
            reads = []
        }
    }

    func fail(with error: any Error) {
        lock.withLock { live?.updates.finish(throwing: error) }
    }

    func rollBackHidingErrors() {
        lock.withLock {
            knowsWindow = false
            hidesErrors = true
        }
    }

    func reconnect() {
        lock.withLock {
            isOnline = true
            publish()
        }
    }

    func change(using random: inout CallSeededRandom) {
        lock.withLock {
            switch Int.random(in: 0..<14, using: &random) {
            case 0..<5: send(using: &random)
            case 5, 6:
                // Both partners at once, or a burst longer than a page.
                for _ in 0..<(Bool.random(using: &random) ? 2 : 60) { send(using: &random) }
            case 7..<10:
                // An edit, a reaction, a deletion. Mostly in the newest page, sometimes past its edge.
                guard let id = messages.suffix(53).randomElement(using: &random)?.messageId,
                      let index = messages.firstIndex(where: { $0.messageId == id }) else { return }
                version += 1
                messages[index].body = "changed \(version)"
                messages[index].digest = String(version)
                note()
            case 10:
                // A purge of some messages, or of all of them.
                messages.removeFirst(Int.random(in: 0...messages.count, using: &random))
                note()
            case 11:
                switchVersionSometimes(using: &random)
            default:
                isOnline.toggle()
                live?.updates.yield(.interrupted)
                publish()
            }
        }
    }

    /// Rolls the server back, or updates it again. Rarely, since a chat then stays with whole pages.
    private func switchVersionSometimes(using random: inout CallSeededRandom) {
        guard Int.random(in: 0..<4, using: &random) == 0 else { return }
        knowsWindow.toggle()
        publish()
    }

    func send(using random: inout CallSeededRandom) {
        lock.withLock {
            version += 1
            // Several messages often share a millisecond, and then sort by id.
            clock += Int.random(in: 0...1, using: &random)
            messages.append(Message(
                messageId: UUID().uuidString.lowercased(), createdAt: clock, body: "hello", digest: String(version)
            ))
            messages.sort { ($0.createdAt, $0.messageId) < ($1.createdAt, $1.messageId) }
            note()
        }
    }

    private var refusal: PaeoniaConvexError {
        .server(code: nil, message: hidesErrors
            ? "[Request ID: 1] Server Error" : "Server Error\nArgumentValidationError: Object contains extra field")
    }

    private var page: Page {
        Page(messages: messages.suffix(50), hasMore: messages.count > 50)
    }

    private func note() {
        moments[page.names, default: []].append(version)
    }

    private func yield(_ page: Page, to continuation: Results.Continuation) {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(page) else { return }
        continuation.yield(.value(data))
    }
}
