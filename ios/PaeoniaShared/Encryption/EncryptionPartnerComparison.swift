import CryptoKit
import Foundation

/// A snapshot of what the two people can check. A proposal can arrive while the
/// QR is on screen. It must not change the meaning of an earlier confirmation.
package nonisolated struct PartnerComparison: Equatable, Sendable {
    package let scope: EncryptionAccessState.VerificationScope
    package let safetyCode: String
    /// A reply may have been lost after the server recorded this device's
    /// proposal. Neither phone can assume the other still has its QR open.
    package let canRedisplayProposal: Bool
    private let expected: String
    private let proposal: String?
    private let response: PartnerScanResponse?

    package init(_ pair: VerifiedPair, directory: EncryptionDirectory? = nil) throws {
        scope = .init(pair)
        let mine = try pair.code(from: pair.own.userID)
        expected = try pair.code(from: pair.peer.userID)
        // Preserve both independent 128-bit fingerprints. Hashing a pair and
        // truncating would let the directory search both sides for a collision.
        let codes = [mine, expected].sorted()
        safetyCode = zip(codes[0].split(separator: " "), codes[1].split(separator: " "))
            .flatMap { [$0, $1] }.joined(separator: " ")
        proposal = pair.active?.comparisonID
        canRedisplayProposal = pair.active?.creatorID == pair.own.userID || pair.active?.acceptedBy != nil
        if let directory, let epoch = pair.active, epoch.creatorID == pair.peer.userID {
            response = try epoch.scanResponse(in: directory)
        } else {
            response = nil
        }
    }

    package var compared: PartnerConfirmation { .init(self, .compared) }

    package func guideChannel(settings: Bool) -> PartnerCheckChannel {
        PartnerCheckChannel(scope: scope, proposal: proposal, settings: settings)
    }

    package func makeQR(now: Date = .now) -> String {
        PartnerScan(context: scope.scanContext(showingHere: true, proposal: proposal), now: now).payload
    }

    package func isOwnQR(_ payload: String) -> Bool {
        PartnerScan(payload, context: scope.scanContext(showingHere: true, proposal: proposal)) != nil
    }

    package func scan(_ payload: String) -> PartnerConfirmation? {
        let context = scope.scanContext(showingHere: false, proposal: proposal)
        guard let scan = PartnerScan(payload, context: context) else { return nil }
        return .init(self, .scanned(scan))
    }

    /// A return proof only enables the question. The person showing the QR
    /// must see that the scan succeeded on their partner's actual screen.
    package func reply(to payload: String) -> PartnerConfirmation? {
        guard let response,
              let scan = PartnerScan(payload, context: scope.scanContext(showingHere: true, proposal: nil)),
              scan.verifies(response) else { return nil }
        return .init(self, .witnessed(scan))
    }

    fileprivate func check(_ evidence: PartnerConfirmation.Evidence) throws -> (code: String, scan: PartnerScan?) {
        switch evidence {
        case .compared: return (expected, nil)
        case let .scanned(scan):
            guard self.scan(scan.payload) != nil else { throw ContentProtectionError.unverified }
            return (expected, proposal == nil ? scan : nil)
        case let .witnessed(scan):
            guard reply(to: scan.payload) != nil else { throw ContentProtectionError.unverified }
            return (expected, nil)
        }
    }
}

package nonisolated struct PartnerConfirmation: Sendable {
    fileprivate enum Evidence: Sendable {
        case compared, scanned(PartnerScan), witnessed(PartnerScan)
    }

    private let shown: PartnerComparison
    private let evidence: Evidence

    fileprivate init(_ shown: PartnerComparison, _ evidence: Evidence) {
        self.shown = shown
        self.evidence = evidence
    }

    package var expiration: Date? {
        switch evidence {
        case .compared: nil
        case let .scanned(scan), let .witnessed(scan): scan.expiration
        }
    }

    package func checked(in directory: EncryptionDirectory) throws -> (code: String, scan: PartnerScan?) {
        let current = try PartnerComparison(directory.activePair(), directory: directory)
        guard current == shown else { throw ContentProtectionError.unverified }
        return try current.check(evidence)
    }
}

/// A fresh, in-person secret. Only the proof over the proposed epoch travels
/// through the directory. Never put the QR bytes into a stored receipt or a log.
package nonisolated struct PartnerScan: Sendable {
    package static let lifetime: TimeInterval = 300
    private let key: SymmetricKey
    private let time: Data
    private let tag: Data

    fileprivate var expiration: Date {
        let issued = time.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return Date(timeIntervalSince1970: Double(issued) + Self.lifetime)
    }

    fileprivate var payload: String { (key.encryptionBytes + time + tag).base64EncodedString() }

    fileprivate init(context: String, now: Date) {
        key = SymmetricKey(size: .bits128)
        time = withUnsafeBytes(of: UInt32(clamping: Int(now.timeIntervalSince1970)).bigEndian) { Data($0) }
        tag = Data(HMAC<SHA256>.authenticationCode(for: Self.offer(context, time), using: key))
    }

    package static func decode(_ payload: String) -> Data? {
        guard payload.utf8.count == 72, let data = Data(base64Encoded: payload),
              data.count == 52, payload == data.base64EncodedString() else { return nil }
        return data
    }

    fileprivate init?(_ payload: String, context: String) {
        guard let data = Self.decode(payload) else { return nil }
        key = SymmetricKey(data: data.prefix(16))
        time = data.subdata(in: 16..<20)
        tag = data.suffix(32)
        guard (0...(Self.lifetime + 60)).contains(expiration.timeIntervalSinceNow),
              HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: Self.offer(context, time), using: key)
        else { return nil }
    }

    private static func offer(_ context: String, _ time: Data) -> Data {
        Data(("pair-qr-show2." + context + ".").utf8) + time
    }

    private func reply(_ challenge: String) -> Data {
        Data(("pair-qr-confirm2." + tag.base64EncodedString() + "." + challenge).utf8)
    }

    package func proof(for challenge: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: reply(challenge), using: key))
    }

    fileprivate func verifies(_ response: PartnerScanResponse) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(response.proof, authenticating: reply(response.challenge), using: key)
    }
}

nonisolated struct PartnerScanResponse: Equatable, Sendable {
    let proof: Data
    let challenge: String
}
