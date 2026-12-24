import CryptoKit
import Foundation

/// The requester shows 128 fresh random bits. The directory carries only a
/// keyed commitment. A fingerprint made entirely of public directory fields
/// would let an operator substitute both the account and its approving phone.
package nonisolated struct TransferCode: Sendable {
    private let key: SymmetricKey

    package init() {
        key = SymmetricKey(size: .bits128)
    }

    package init(entered: String) throws {
        let text = entered.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard text.utf8.count == 32, text.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw ContentProtectionError.unverified
        }
        var bytes = Data()
        var index = text.startIndex
        for _ in 0..<16 {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { throw ContentProtectionError.unverified }
            bytes.append(byte)
            index = next
        }
        key = SymmetricKey(data: bytes)
    }

    package var display: String {
        key.encryptionBytes.enumerated().map { index, byte in
            (index > 0 && index.isMultiple(of: 2) ? " " : "") + String(format: "%02X", byte)
        }.joined()
    }

    private func derived(_ label: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key, info: Data(("no.paeonia.transfer1." + label).utf8), outputByteCount: 32
        )
    }

    private func context(
        for device: EncryptionDevice, scope: RecoveryScope, owner: UUID, approver: EncryptionAccount,
        pair: (couple: UUID?, epoch: UUID?)
    ) -> Data {
        let fields = [
            "transfer1", scope.rawValue, owner.encryptionID, approver.transcript, device.transcript,
            pair.couple?.encryptionID ?? "-", pair.epoch?.encryptionID ?? "-"
        ]
        return Data(fields.joined(separator: ".").utf8)
    }

    func commitment(
        for device: EncryptionDevice, scope: RecoveryScope, owner: UUID, approver: EncryptionAccount,
        pair: (couple: UUID?, epoch: UUID?)
    ) -> Data {
        let message = context(
            for: device, scope: scope, owner: owner, approver: approver, pair: pair
        )
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: derived("commitment")))
    }

    package func validate(_ request: EncryptionRequest, under approver: EncryptionAccount) throws {
        let message = context(
            for: request.device, scope: request.scope, owner: request.archiveID, approver: approver,
            pair: (request.coupleID, request.epochID)
        )
        guard request.approverArchiveID == approver.archiveID, request.approverID == approver.userID,
              HMAC<SHA256>.isValidAuthenticationCode(
                request.commitment, authenticating: message, using: derived("commitment")
              )
        else { throw ContentProtectionError.unverified }
    }

    /// There is deliberately no non-PSK variant of a device approval.
    package func wrap(
        _ payload: Data, for request: EncryptionRequest, from keys: InstallationKeys
    ) throws -> Data {
        let context = Data(try request.transcript.utf8)
        var sender = try HPKE.Sender(
            recipientKey: request.device.agreement, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: Data("no.paeonia.approval1".utf8), authenticatedBy: keys.agreement,
            presharedKey: derived("hpke"), presharedKeyIdentifier: request.commitment
        )
        return try sender.encapsulatedKey + sender.seal(payload, authenticating: context)
    }

    package func open(
        _ packet: Data, for request: EncryptionRequest, using keys: InstallationKeys, from issuer: EncryptionDevice
    ) throws -> Data {
        guard packet.count >= 81 else { throw ContentProtectionError.malformed }
        var recipient = try HPKE.Recipient(
            privateKey: keys.agreement, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("no.paeonia.approval1".utf8),
            encapsulatedKey: Data(packet.prefix(65)), authenticatedBy: issuer.agreement,
            presharedKey: derived("hpke"), presharedKeyIdentifier: request.commitment
        )
        return try recipient.open(Data(packet.dropFirst(65)), authenticating: Data(request.transcript.utf8))
    }
}
