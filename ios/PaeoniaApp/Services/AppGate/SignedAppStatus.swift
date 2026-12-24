import CryptoKit
import Foundation

/// The status the operator signed, which is the only one this build obeys. `scripts/app-status` signs it
/// on the operator's Mac with a key that is not in Cloudflare, and the relay passes it on as the `signed`
/// field of `GET /status`. So whoever can answer for the relay's address cannot write a status, and no
/// text of their own reaches a screen. They can keep a status from a phone, and a phone that gets none
/// is open. They can also serve an older status the operator signed to a phone that has not obeyed a
/// newer one (`supersedes`), and keep the lift from a phone that shows a screen, which then keeps a
/// maintenance notice until its `until` and an update screen until the app is next launched.
///
/// `signed` is `<base64url of the status JSON>.<base64url of the signature>`: an Ed25519 signature over
/// `context` followed by the first part as text. The JSON is `{"v": 1, "issued_at": <seconds>,
/// "minimum_build"?, "maintenance"?: {"en", "nb", "until": <seconds>}}`.
nonisolated struct SignedAppStatus: Equatable, Sendable {
    /// The operator's public keys, 32 bytes each in base64. A status signed by any of them counts, so a
    /// build can ship with the next key before the operator signs with it. `scripts/app-status public-key`
    /// prints the one on the operator's Mac, and the script refuses to sign with a key missing here.
    static let operatorKeys: [Curve25519.Signing.PublicKey] = ["75JtdCh4URHzt9hxBOR2vmjoTr9zLVI2WmOa9kSmyQU="]
        .compactMap { Data(base64Encoded: $0) }
        .compactMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }

    /// Signed in front of the status, so a signature from the key means an app status and nothing else.
    static let context = "paeonia-app-status-v1."
    /// A status dated further ahead than this is ignored. One signed with a wrong clock would otherwise
    /// make the phone refuse every later status as older.
    static let clockSlack: TimeInterval = 24 * 3_600

    let status: AppStatus
    let issuedAt: Date

    init(status: AppStatus, issuedAt: Date) {
        self.status = status
        self.issuedAt = issuedAt
    }

    /// The status in the relay's answer when one of `keys` signed it, or nil. The answer's unsigned
    /// `minimum_build` and `maintenance`, which builds up to 1.0.2 obey, are not read.
    init?(response: Data, keys: [Curve25519.Signing.PublicKey] = operatorKeys) {
        guard let signed = (try? JSONDecoder().decode(Envelope.self, from: response))?.signed else { return nil }
        let parts = signed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
            let payload = Data(base64URL: parts[0]),
            let signature = Data(base64URL: parts[1]),
            keys.contains(where: { $0.isValidSignature(signature, for: Data((Self.context + parts[0]).utf8)) }),
            let header = try? JSONDecoder().decode(Header.self, from: payload),
            header.version == 1,
            let status = try? JSONDecoder().decode(AppStatus.self, from: payload)
        else { return nil }
        self.init(status: status, issuedAt: Date(timeIntervalSince1970: header.issuedAt))
    }

    /// What the status says at `now`. A maintenance notice ends at its `until`, and one that names no end
    /// is not shown. A notice the operator has lifted can then be served again only until it would have
    /// ended anyway, also to a phone that never saw it lifted.
    func status(at now: Date) -> AppStatus {
        guard let until = status.maintenance?.until, now.timeIntervalSince1970 < until else {
            return AppStatus(minimumBuild: status.minimumBuild, maintenance: nil)
        }
        return status
    }

    /// Whether to obey this status in place of the newest one this phone has obeyed, signed at
    /// `newestSeen`. An older one is somebody serving a status the operator has since replaced.
    func supersedes(newestSeen: Date?, now: Date) -> Bool {
        issuedAt <= now.addingTimeInterval(Self.clockSlack) && newestSeen.map { issuedAt >= $0 } ?? true
    }

    private struct Envelope: Decodable {
        let signed: String?
    }

    private struct Header: Decodable {
        let version: Int
        let issuedAt: TimeInterval

        enum CodingKeys: String, CodingKey {
            case version = "v"
            case issuedAt = "issued_at"
        }
    }
}

nonisolated extension Data {
    /// The bytes of unpadded base64url text, or nil.
    fileprivate init?(base64URL text: Substring) {
        let isBase64URL = text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard isBase64URL else { return nil }
        let standard = text.replacing("-", with: "+").replacing("_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4))
    }
}
