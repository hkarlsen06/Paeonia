import Foundation
import Synchronization

nonisolated struct Failure: Error {
    let check: String
    init(_ check: String) { self.check = check }
}

nonisolated func require(_ ok: Bool, _ check: String) throws {
    if !ok { throw Failure(check) }
}

nonisolated struct Fixture: Decodable {
    struct Login: Decodable, Sendable {
        let id: UUID
        let token: String
    }
    let alice: Login
    let bob: Login
    let host: URL
    let call: UUID
    let nextCall: UUID
}

// A new instance has neither the prior device keys nor a synchronized backup.
private nonisolated final class Memory: EncryptionStorage {
    private let values = Mutex<[Bool: [String: Data]]>([:])

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        values.withLock { $0[synchronized]?[name] }
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        try values.withLock {
            try require($0[synchronized]?[name] == nil, "immutable secret")
            $0[synchronized, default: [:]][name] = value
        }
    }

    func names(synchronized: Bool) throws -> [String] {
        values.withLock { Array($0[synchronized, default: [:]].keys) }
    }
}

nonisolated struct Device {
    let client: PaeoniaConvexClient
    let coordinator: EncryptionCoordinator

    init(_ user: Fixture.Login, host: URL) throws {
        try require(host.host == "127.0.0.1" && host.scheme == "http" && host.port != nil, "loopback API")
        client = PaeoniaConvexClient(
            deploymentURL: host, session: URLSession(configuration: .ephemeral),
            encryption: PaeoniaEncryption(retries: nil)
        ) { user.token }
        coordinator = EncryptionCoordinator(
            vault: EncryptionVault(user: user.id, storage: Memory()), remote: EncryptionGateway(client: client)
        )
    }

    @discardableResult
    func update(_ action: EncryptionAction = .refresh) async throws -> EncryptionAccessState.Phase {
        let result = try await coordinator.resolve(action)
        if let session = result.session { client.encryption.install(session) } else { client.encryption.lock() }
        return result.state.phase
    }

    func create() async throws {
        try require(try await update() == .setup, "new account")
        try await update(.create)
        _ = try client.encryption.requireIdentity()
    }

    func verify(with partner: Device) async throws {
        guard case .verify(let myCode) = try await update(),
              case .verify(let theirCode) = try await partner.update() else { throw Failure("two codes") }
        try require(myCode != theirCode, "directional codes")
        try await update(.verify(code: theirCode))
        try await partner.update(.verify(code: myCode))
        try require(try await update() == .ready, "first device ready")
        try require(try await partner.update() == .ready, "second device ready")
        let first = try client.encryption.requireIdentity()
        let second = try partner.client.encryption.requireIdentity()
        try require(first.partnerID == second.userID && first.userID == second.partnerID, "verified pair")
        try require(first.epochID != nil && first.epochID == second.epochID, "accepted epoch")
    }

    func recover(with partner: Device, call: UUID) async throws {
        try require(try await update() == .recovery(partnerAvailable: true), "loss with no key backup")
        guard case .request(let code, _, .released) = try await update(.request(.released)),
              let request = try await partner.coordinator.resolve().state.requests.first(where: { $0.scope == .released })
        else { throw Failure("request partner assistance") }
        try await requireLocked(call: call)
        try await partner.update(.approve(request: request.id, code: code))
        guard case .verify = try await update() else { throw Failure("verification required after loss") }
    }
}

@main
struct RelayProof {
    static func main() async {
        do {
            try await run(JSONDecoder().decode(Fixture.self, from: FileHandle.standardInput.readDataToEndOfFile()))
        } catch {
            let reason = (error as? Failure)?.check ?? String(describing: type(of: error))
            print("Local relay proof failed at \(reason)")
            exit(1)
        }
    }

    static func run(_ fixture: Fixture) async throws {
        let alice = try Device(fixture.alice, host: fixture.host)
        let bob = try Device(fixture.bob, host: fixture.host)
        try await alice.create()
        try await bob.create()
        try await alice.client.mutation("fixture:pair")
        try await alice.verify(with: bob)
        let lost = try bob.client.encryption.requireIdentity()
        print("Two enrolled accounts verified one another")
        let old = try await Channels(alice, bob, call: fixture.call)
        let previous = try await old.exchange()
        print("Drawing, game, presence, SDP offer and answer and both ICE candidates verified in order")
        let replacement = try Device(fixture.bob, host: fixture.host)
        try replacement.requireLocked(call: fixture.call)
        try await replacement.recover(with: alice, call: fixture.call)
        try await alice.verify(with: replacement)
        let current = try replacement.client.encryption.requireIdentity()
        try require(lost.deviceID != current.deviceID && lost.epochID != current.epochID, "new installation and epoch")
        print("Partner-assisted recovery with a fresh installation and a new mutually accepted epoch passed")
        let fresh = try await Channels(alice, replacement, call: fixture.nextCall)
        defer {
            for room in fresh.rooms { room.close() }
        }
        let sent = try await fresh.exchange()
        for room in fresh.rooms { try await room.requireDenied(to: bob, call: fixture.nextCall) }
        print("The retired installation's same-account login was refused all four current tickets")
        for room in old.rooms { try await room.requireIsolated() }
        try replacement.requireNoAccess(canvas: previous.canvas, offer: previous.offer, call: fixture.call)
        try bob.requireNoAccess(canvas: sent.canvas, offer: sent.offer, call: fixture.nextCall)
        try bob.requireRetired(by: alice, call: fixture.nextCall)
        print("Neither session accepts the other epoch's sealed drawing or signaling")
        try await alice.client.mutation("fixture:revoke")
        for room in old.rooms { try await room.requireRevoked() }
        _ = try await fresh.exchange()
        try require(try await bob.update() != .ready, "lost device must re-enroll")
        try bob.requireLocked(call: fixture.nextCall)
        print("Fresh rooms survived the delayed cutoff. All old sockets closed and old tickets were refused")
    }
}
