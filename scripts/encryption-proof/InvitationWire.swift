import Foundation
import Synchronization

/// Inspect the client's actual JSON before forwarding it to the disposable server.
/// One private-invite run occupies its own process. Keep only counts and synthetic needles.
nonisolated final class InvitationWire: URLProtocol, @unchecked Sendable {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InvitationWire.self]
        return URLSession(configuration: configuration)
    }()

    private struct Inspection {
        var needles = [Data("pi1.".utf8)]
        var counts: [String: Int] = [:]
    }

    private static let inspection = Mutex(Inspection())
    private let forwarding = Mutex<URLSessionDataTask?>(nil)

    static func watch(_ url: URL, home: URL) throws {
        guard let fragment = url.fragment(), fragment.hasPrefix("pi1.") else { throw ContentProtectionError.malformed }
        let token = String(fragment.dropFirst(4))
        let body = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard token.utf8.count == 118, let decoded = Data(base64Encoded: body + "=="), decoded.count == 88 else {
            throw ContentProtectionError.malformed
        }
        let secret = Data(decoded.suffix(32))
        let encoded = secret.base64EncodedString().replacingOccurrences(of: "=", with: "")
        let urlSafe = encoded.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let raw = Data(token.utf8)
        inspection.withLock {
            $0.needles += [raw, Data(body.utf8), decoded, secret, Data(encoded.utf8), Data(urlSafe.utf8)]
        }
        // The parent removes this immediately and checks logs, retry files and the database export.
        let path = home.appending(path: "private-invite.canary").path
        guard FileManager.default.createFile(atPath: path, contents: raw, attributes: [.posixPermissions: 0o600])
        else { throw ContentProtectionError.locked }
    }

    @MainActor static func checkCoverage() throws {
        let counts = inspection.withLock { $0.counts }
        for path in ["pairing:create_pairing_invite", "pairing:preview_pairing_invite",
                     "pairing:accept_pairing_invite", "encryption:propose_epoch", "encryption:accept_epoch"] {
            guard counts[path] == 1 else { throw Proof.Failure(check: "unexpected request count for " + path) }
        }
        guard counts["encryption:directory_state"] != nil else { throw Proof.Failure(check: "missing directory reads") }
    }

    private static func inspect(_ body: Data) throws {
        guard let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let path = request["path"] as? String else { throw ContentProtectionError.malformed }
        var payloads = [body, try JSONSerialization.data(withJSONObject: request, options: .withoutEscapingSlashes)]
        if path == "encryption:propose_epoch" {
            guard let args = request["args"] as? [String: Any], let epoch = args["epoch"] as? [String: Any],
                  let encoded = epoch["envelope"] as? String, let envelope = Data(base64Encoded: encoded)
            else { throw ContentProtectionError.malformed }
            payloads.append(envelope)
            payloads.append(try JSONSerialization.data(
                withJSONObject: JSONSerialization.jsonObject(with: envelope), options: .withoutEscapingSlashes
            ))
        }
        try inspection.withLock { evidence in
            for payload in payloads where evidence.needles.contains(where: { payload.range(of: $0) != nil }) {
                throw ContentProtectionError.wrongContext
            }
            evidence.counts[path, default: 0] += 1
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            guard request.url?.host() == "127.0.0.1", request.url?.scheme == "http", request.httpMethod == "POST"
            else { throw ContentProtectionError.wrongContext }
            let body = try readBody()
            try Self.inspect(body)
            var outgoing = request
            outgoing.httpBody = body
            let transfer = URLSession.paeonia.dataTask(with: outgoing) { [self] data, response, error in
                guard let data, let response, error == nil else {
                    client?.urlProtocol(self, didFailWithError: error ?? URLError(.badServerResponse))
                    return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            forwarding.withLock { $0 = transfer }
            transfer.resume()
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func readBody() throws -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { throw ContentProtectionError.malformed }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else { throw ContentProtectionError.malformed }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    override func stopLoading() {
        forwarding.withLock { $0?.cancel() }
    }
}
