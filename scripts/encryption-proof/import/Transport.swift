import Foundation
import Synchronization

/// Test transport for the production URLSession client. The child process has one JSON
/// request in flight at a time. No HTTP socket is opened and no session is carried in the pipe.
nonisolated final class ImportTransport: URLProtocol, @unchecked Sendable {
    private static let responses = Mutex<[String: Data]>([:])

    static func exchange(_ command: [String: Any]) throws -> Data {
        let encoded = try JSONSerialization.data(withJSONObject: command)
        try FileHandle.standardOutput.write(contentsOf: encoded + Data([10]))
        guard let line = readLine() else { throw URLError(.cannotConnectToHost) }
        return Data(line.utf8)
    }

    static func response(_ caller: String, _ path: String) throws -> Data {
        guard let data = responses.withLock({ $0[caller + path] }) else {
            throw Failure("no response for " + path)
        }
        return data
    }

    override static func canInit(with request: URLRequest) -> Bool { true }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard let url = request.url, url.host() == "proof.invalid", request.httpMethod == "POST",
                  request.value(forHTTPHeaderField: "Cache-Control") == "no-store",
                  let caller = ["owner", "partner", "next"].first(where: {
                      request.value(forHTTPHeaderField: "Authorization") == "Bearer " + $0
                  }),
                  var command = try JSONSerialization.jsonObject(with: body()) as? [String: Any],
                  let path = command["path"] as? String else { throw Failure("unroutable request") }
            command["caller"] = caller
            command["kind"] = url.lastPathComponent
            let result = try Self.responses.withLock { saved in
                let data = try Self.exchange(command)
                guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw Failure("missing reply")
                }
                if reply["dropped"] as? Bool == true { throw URLError(.networkConnectionLost) }
                if let value = reply["value"] {
                    saved[caller + path] = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
                }
                return data
            }
            guard let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
            ) else { throw Failure("invalid response") }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: result)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func body() throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { throw Failure("missing request") }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            let length = stream.read(&buffer, maxLength: buffer.count)
            if length == 0 { return result }
            guard length > 0 else { throw Failure("failed body") }
            result.append(contentsOf: buffer.prefix(length))
        }
    }

    override func stopLoading() {}
}

/// A separate in-memory installation per user. No test material enters the Keychain.
nonisolated private final class TestVault: EncryptionStorage {
    private let items = Mutex<[Bool: [String: Data]]>([:])

    func read(_ name: String, synchronized: Bool) -> Data? {
        items.withLock { $0[synchronized]?[name] }
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        try items.withLock { all in
            guard all[synchronized]?[name] == nil else { throw Failure("immutable vault item") }
            all[synchronized, default: [:]][name] = value
        }
    }

    func names(synchronized: Bool) -> [String] {
        items.withLock { Array($0[synchronized, default: [:]].keys) }
    }
}

nonisolated struct TestPhone {
    let caller: String
    let client: PaeoniaConvexClient
    let coordinator: EncryptionCoordinator
    private let storage = TestVault()

    init(
        _ caller: String, user: UUID, home: URL, syncing source: TestPhone? = nil,
        endOtherSignIns: @escaping @Sendable () async throws -> Void = { throw Failure("unexpected sign-out") }
    ) throws {
        self.caller = caller
        if let source {
            for name in source.storage.names(synchronized: true) {
                guard let item = source.storage.read(name, synchronized: true) else {
                    throw Failure("missing cloud item")
                }
                try storage.insert(item, name: name, synchronized: true)
            }
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ImportTransport.self]
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: home.appending(path: caller)))
        guard let url = URL(string: "https://proof.invalid") else { throw Failure("configuration") }
        client = PaeoniaConvexClient(
            deploymentURL: url, session: URLSession(configuration: config), encryption: service
        ) { caller }
        coordinator = EncryptionCoordinator(
            vault: EncryptionVault(user: user, storage: storage), remote: EncryptionGateway(client: client),
            endOtherSignIns: endOtherSignIns
        )
    }

    @discardableResult
    func update(_ action: EncryptionAction = .refresh) async throws -> EncryptionAccessState.Phase {
        let result = try await coordinator.resolve(action)
        if let session = result.session { client.encryption.install(session) } else { client.encryption.lock() }
        return result.state.phase
    }

    func raw(_ path: String) throws -> Data { try ImportTransport.response(caller, path) }

    func live<Value: Decodable>(_ type: Value.Type, _ path: String) throws -> Value {
        let data = try ContentWire.live(raw(path), path: path, encryption: client.encryption)
        return try PaeoniaConvexClient.decoder.decode(type, from: data)
    }
}

nonisolated struct Failure: Error {
    let step: String
    init(_ step: String) { self.step = step }
}

nonisolated func verify(_ value: Bool, _ step: String) throws {
    guard value else { throw Failure(step) }
}
