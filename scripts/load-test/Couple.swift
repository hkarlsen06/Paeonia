import Foundation
import Synchronization

/// One synthetic couple: two enrolled installations that pair, build up history and then use the app
/// the way two foregrounded phones do. Each stage is one run of this process. The app's own client
/// (`PaeoniaConvexClient` and `ContentWire`) seals every write and verifies every read. The input on
/// stdin names the couple and a local token broker; tokens never reach stdout or the arguments.
@main
struct Couple {
    nonisolated struct Config: Decodable, Sendable {
        nonisolated struct Person: Decodable, Sendable {
            let person: Int
            let id: UUID
            let name: String
        }

        let stage: String
        let host: URL
        let broker: URL
        let key: String
        let couple: Int
        let people: [Person]
        let home: URL
        let photos: [String]
        /// relay.mjs, which holds the relay sockets.
        let relay: String
        let history: History?
        let run: Run?
    }

    nonisolated struct History: Decodable, Sendable {
        let messages: Int
        let photos: Int
        let notes: Int
        let games: Int
        let fixes: Int
    }

    nonisolated struct Run: Decodable, Sendable {
        /// Wall-clock start in milliseconds, shared with the subscription process.
        let start: Int64
        let seconds: Double
        /// Per device: [offset seconds, screen] where screen is chat, us or games.
        let schedule: [[Segment]]
        let chatGap: [Double]
        let photoEvery: Double
        let noteEvery: Double

        enum CodingKeys: String, CodingKey {
            case start, seconds, schedule, chatGap = "chat_gap", photoEvery = "photo_every", noteEvery = "note_every"
        }
    }

    nonisolated struct Segment: Decodable, Sendable {
        let at: Double
        let screen: String

        init(from decoder: any Decoder) throws {
            var values = try decoder.unkeyedContainer()
            at = try values.decode(Double.self)
            screen = try values.decode(String.self)
        }
    }

    struct Stop: Error { let stage: String }

    static func main() async {
        var stage = "input"
        do {
            let config = try JSONDecoder().decode(Config.self, from: FileHandle.standardInput.readDataToEndOfFile())
            guard config.host.scheme == "https", config.broker.host() == "127.0.0.1", config.people.count == 2 else {
                throw Stop(stage: "configuration")
            }
            stage = config.stage
            let broker = Broker(url: config.broker, key: config.key)
            let pair = Pair(
                couple: config.couple,
                devices: try config.people.enumerated().map { slot, person in
                    try Device(person, slot: slot, config: config, broker: broker)
                },
                photos: config.photos,
                relay: RelayHelper(script: config.relay)
            )
            switch config.stage {
            case "pair": try await pair.pair()
            case "history":
                guard let history = config.history else { throw Stop(stage: "history input") }
                try await pair.history(history)
            case "run":
                guard let run = config.run else { throw Stop(stage: "run input") }
                try await pair.run(run)
            default: throw Stop(stage: "unknown stage")
            }
            Log.event(["k": "stage", "c": config.couple, "stage": stage, "ok": true])
            exit(0)
        } catch {
            Log.event(["k": "stage", "stage": stage, "ok": false, "err": Log.describe(error)])
            exit(1)
        }
    }
}

/// Hands out short-lived Convex tokens from the orchestrator, which holds the Clerk secret.
nonisolated final class Broker: Sendable {
    let url: URL
    let key: String
    private let cache = Mutex<[Int: (token: String, expires: Date)]>([:])

    init(url: URL, key: String) {
        self.url = url
        self.key = key
    }

    func token(_ person: Int) async throws -> String {
        if let saved = cache.withLock({ $0[person] }), saved.expires.timeIntervalSinceNow > 120 { return saved.token }
        nonisolated struct Issued: Decodable {
            let jwt: String
            let exp: Double
        }
        var request = URLRequest(url: url.appending(queryItems: [URLQueryItem(name: "u", value: String(person))]))
        request.setValue(key, forHTTPHeaderField: "X-Load-Key")
        let (data, response) = try await URLSession.paeonia.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PaeoniaConvexError.notAuthenticated }
        let issued = try JSONDecoder().decode(Issued.self, from: data)
        cache.withLock { $0[person] = (issued.jwt, Date(timeIntervalSince1970: issued.exp)) }
        return issued.jwt
    }
}

/// JSON lines on stdout: timings and outcomes only, never content, tokens or keys.
nonisolated enum Log {
    private static let output = Mutex(FileHandle.standardOutput)

    static func now() -> Int64 { Int64((Date.now.timeIntervalSince1970 * 1_000).rounded()) }

    static func event(_ fields: [String: Any]) {
        var row = fields
        row["t"] = now()
        guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        output.withLock { $0.write(data + Data("\n".utf8)) }
    }

    static func describe(_ error: any Error) -> String {
        if let stop = error as? Couple.Stop { return "stop " + stop.stage }
        if case let .server(code, message)? = error as? PaeoniaConvexError, code == "53300" {
            // The message names the limiter, never content.
            return "server 53300 " + message.replacingOccurrences(of: "too many requests: ", with: "")
        }
        if case let .server(code, message)? = error as? PaeoniaConvexError, code == "23514" {
            // Check violations name the rule in a fixed server string.
            return "server 23514 " + message
        }
        if let error = error as? ContentProtectionError { return "protection \(error)" }
        let text = error.logDescription
        if text == String(describing: type(of: error)) {
            let failure = error as NSError
            return "\(failure.domain) \(failure.code)"
        }
        return text
    }
}

/// A heterogenous JSON argument object for paths whose gateway lives in the app target.
nonisolated enum JSON: Encodable, Sendable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByIntegerLiteral, ExpressibleByNilLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    case string(String), number(Double), integer(Int64), bool(Bool), null, array([JSON]), object([String: JSON])

    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int64) { self = .integer(value) }
    init(nilLiteral: ()) { self = .null }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(uniqueKeysWithValues: elements)) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }

    static func id(_ value: UUID) -> JSON { .string(value.encryptionID) }
    static func date(_ value: Date) -> JSON { .string(PaeoniaConvexClient.formatISO8601(value)) }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    func merging(_ other: [String: JSON]) -> JSON {
        guard case var .object(values) = self else { return self }
        values.merge(other) { _, new in new }
        return .object(values)
    }
}

/// Any decoded JSON value, for reading a few fields of a row without a full model.
nonisolated struct Loose: Decodable, @unchecked Sendable {
    let value: Any?

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = nil }
        else if let bool = try? container.decode(Bool.self) { value = bool }
        else if let number = try? container.decode(Double.self) { value = number }
        else if let string = try? container.decode(String.self) { value = string }
        else if let array = try? container.decode([Loose].self) { value = array.map(\.value) }
        else { value = try container.decode([String: Loose].self).mapValues(\.value) }
    }

    subscript(_ key: String) -> Any? { (value as? [String: Any?])?[key] ?? nil }
}

/// One installation on one simulated phone.
final class Device {
    let slot: Int
    let couple: Int
    let person: Int
    let userID: UUID
    let name: String
    let home: URL
    let storage: LocalStorage
    let client: PaeoniaConvexClient
    let coordinator: EncryptionCoordinator
    private var clientID: UUID
    private var sequence: Int64

    private nonisolated struct Saved: Codable {
        let clientID: UUID
        let sequence: Int64
    }

    init(_ person: Couple.Config.Person, slot: Int, config: Couple.Config, broker: Broker) throws {
        self.slot = slot
        couple = config.couple
        self.person = person.person
        userID = person.id
        name = person.name
        home = config.home.appending(path: person.id.encryptionID)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        storage = LocalStorage(base: home, install: "phone")
        let keys = PaeoniaEncryption(retries: ContentRetryStore(directory: home.appending(path: "phone.operations")))
        let index = person.person
        client = PaeoniaConvexClient(deploymentURL: config.host, encryption: keys) { try await broker.token(index) }
        coordinator = EncryptionCoordinator(
            vault: EncryptionVault(user: person.id, storage: storage), remote: EncryptionGateway(client: client),
            endOtherSignIns: {}
        )
        if let data = try? Data(contentsOf: home.appending(path: "client.json")),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            clientID = saved.clientID
            sequence = saved.sequence
        } else {
            clientID = UUID()
            sequence = 0
        }
    }

    func operation() -> SyncClientOperation {
        sequence += 1
        let saved = Saved(clientID: clientID, sequence: sequence)
        try? JSONEncoder().encode(saved).write(to: home.appending(path: "client.json"), options: .atomic)
        return SyncClientOperation(clientID: clientID, clientSequence: sequence)
    }

    /// The op fields of a new client operation, and its id.
    func op() -> (fields: [String: JSON], id: UUID) {
        let made = operation()
        return ([
            "p_client_operation_id": .id(made.id), "p_client_id": .id(made.clientID),
            "p_client_sequence": .integer(made.clientSequence), "p_local_created_at": .date(made.localCreatedAt),
        ], made.id)
    }

    @discardableResult
    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        let result = try await measure("encryption:resolve") { try await self.coordinator.resolve(action) }
        if let session = result.session { client.encryption.install(session) } else { client.encryption.lock() }
        return result
    }

    var identity: EncryptionIdentity {
        get throws { try client.encryption.requireOnlineIdentity() }
    }

    func measure<Result>(_ label: String, _ body: () async throws -> Result) async throws -> Result {
        let start = ContinuousClock.now
        do {
            let result = try await body()
            record(label, start, nil)
            return result
        } catch {
            record(label, start, error)
            throw error
        }
    }

    private func record(_ label: String, _ start: ContinuousClock.Instant, _ error: (any Error)?) {
        let elapsed = start.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
        var row: [String: Any] = ["k": "call", "c": couple, "d": slot, "p": label, "ms": (ms * 10).rounded() / 10]
        if let error { row["err"] = Log.describe(error) }
        Log.event(row)
    }

    func query<Result: Decodable>(_ path: String, _ args: JSON = [:]) async throws -> Result {
        try await measure(path) { try await self.client.query(path, args: args) }
    }

    func mutation<Result: Decodable>(_ path: String, _ args: JSON = [:]) async throws -> Result {
        try await measure(path) { try await self.client.mutation(path, args: args) }
    }

    func send(_ path: String, _ args: JSON = [:]) async throws {
        try await measure(path) { try await self.client.mutation(path, args: args) }
    }

    /// The two fields LocationWrite adds before LocationProtection removes them again.
    func expected() throws -> [String: JSON] {
        let me = try identity
        guard let couple = me.coupleID else { throw Couple.Stop(stage: "no couple") }
        return ["p_expected_owner_id": .id(me.userID), "p_expected_couple_id": .id(couple)]
    }
}
