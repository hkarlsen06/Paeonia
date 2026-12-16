#if DEBUG && targetEnvironment(simulator)
import Darwin
import Foundation
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

enum SimulatorProofFailure: Error {
    case stage(StaticString)
    case handoff, request, membership, login, write, initialPage, livePhoto, liveUpdate
    case persistence, lock, cleanup, wire
    case protection(ContentProtectionError), http(Int), server, transport(Int), decode

    init(_ response: PaeoniaConvexError) {
        switch response {
        case let .http(status, _): self = .http(status)
        case .server: self = .server
        case .notAuthenticated: self = .login
        }
    }
}

struct SimulatorProof: Decodable {
    let host: URL
    let marker: String?
    let rotated: Bool?
    let automaticInvite: AutomaticInvite?
    let typedHandoff: Bool?
    let frame: Data?
    let upgrade: Upgrade?
    let first: Login
    let second: Login

    enum AutomaticInvite: String, Decodable { case link, typed }

    struct Upgrade: Decodable {
        let thread: UUID
        let message: UUID
        let story: UUID
        let media: UUID
    }

    enum Journey: String {
        case live = "app-live"
        case review = "app-review"
        case upgrade = "app-upgrade"
        case hosted = "app-hosted"

        var directory: URL? {
            guard let source = ProcessInfo.processInfo.environment["PAEONIA_IOS_SOURCE_ROOT"],
                  source.hasPrefix("/") else {
                return nil
            }
            let folder = URL(filePath: source).deletingLastPathComponent().appending(path: ".build/e2ee/\(rawValue)")
            var info = stat()
            guard lstat(folder.path(), &info) == 0, info.st_uid == getuid(), info.st_mode == S_IFDIR | 0o700,
                  FileManager.default.fileExists(atPath: folder.appending(path: "input").path()) else { return nil }
            return folder
        }
    }

    static func run(_ journey: Journey, _ check: (SimulatorProof) async throws -> Void) async throws {
        guard let directory = journey.directory else { throw Failure.handoff }
        let result = try SimulatorProof.open(directory.appending(path: "result"), mode: O_RDWR)
        var status: UInt8 = 45
        defer {
            _ = Darwin.write(result, &status, 1)
            Darwin.close(result)
        }
        do {
            let input = directory.appending(path: "input")
            let config = try await SimulatorProof.receive(input, hosted: journey == .hosted)
            try config.validateInvitation(for: journey)
            try await check(config)
            status = 43
        } catch let reason as ContentProtectionError {
            throw Failure.protection(reason)
        } catch let response as PaeoniaConvexError {
            throw Failure(response)
        } catch let reason as URLError {
            throw Failure.transport(reason.errorCode)
        } catch is DecodingError {
            throw Failure.decode
        } catch let reason as StoriesLivePhoto.Failure {
            throw reason
        } catch {
            // Testing may print arbitrary associated values of an error, including a server response.
            throw (error as? Failure) ?? Failure.request
        }
    }

    private func validateInvitation(for journey: Journey) throws {
        if journey == .hosted, automaticInvite != .typed || typedHandoff != nil { throw Failure.handoff }
        guard automaticInvite == nil || journey == .review || journey == .hosted else { throw Failure.handoff }
        if typedHandoff == true, journey != .review || automaticInvite != nil { throw Failure.handoff }
    }

    private static func open(_ url: URL, mode: Int32) throws -> Int32 {
        let descriptor = Darwin.open(url.path(), mode | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure.handoff }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_mode == S_IFIFO | 0o600 else {
            Darwin.close(descriptor)
            throw Failure.handoff
        }
        return descriptor
    }

    /// Only the hosted journey reaches the service that the App Store build uses.
    private static let hostedService = "https://api.paeonia.no"

    private static func receive(_ url: URL, hosted: Bool) async throws -> Self {
        let descriptor = try open(url, mode: O_RDONLY)
        defer { Darwin.close(descriptor) }
        let deadline = ContinuousClock.now + .seconds(45)
        var input = Data()
        var buffer = [UInt8](repeating: 0, count: 32_768)
        while input.last != 10 {
            guard input.count < 8_388_608, ContinuousClock.now < deadline else { throw Failure.handoff }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                input.append(buffer, count: count)
            } else {
                guard count == 0 || errno == EAGAIN || errno == EINTR else { throw Failure.handoff }
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        let value = try JSONDecoder().decode(Self.self, from: input)
        let port = value.host.port ?? 0
        guard hosted || (1...65_535).contains(port), value.first.id != value.second.id,
              value.host.absoluteString == (hosted ? hostedService : "http://127.0.0.1:\(port)") else {
            throw Failure.handoff
        }
        return value
    }

    struct Login: Decodable {
        let id: UUID
        let token: String
        let local: [String: Data]
        let cloud: [String: Data]

        func client(
            at host: URL, check: (EncryptionAccessState) throws -> Void = { _ in }
        ) async throws -> PaeoniaConvexClient {
            let storage = LifecycleStore()
            for (name, value) in local { try storage.insert(value, name: name, synchronized: false) }
            for (name, value) in cloud { try storage.insert(value, name: name, synchronized: true) }
            let client = PaeoniaConvexClient(deploymentURL: host, encryption: .inMemory()) { token }
            let coordinator = EncryptionCoordinator(
                vault: EncryptionVault(user: id, storage: storage), remote: EncryptionGateway(client: client)
            )
            let resolution = try await coordinator.resolve()
            guard resolution.state.phase == .ready, let session = resolution.session,
                  session.identity.userID == id else { throw Failure.membership }
            try check(resolution.state)
            client.encryption.install(session)
            return client
        }
    }
}
#endif
