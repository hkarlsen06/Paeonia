import CryptoKit
import Foundation

/// One fixed CPace exchange per invitation on each installation. All
/// cryptographic decisions are local. Convex only relays the public packets between installations.
nonisolated struct TypedInvitationExchange {
    typealias Frame = TypedInvitation.Message
    typealias Endpoint = EncryptionCoordinator.Endpoint

    enum Progress {
        case waiting
        case publish(Frame)
        case verified(PrivatePairingInvitation)
    }

    private let store: TypedInvitationStore
    private let entry: TypedInvitation
    private let route: TypedInvitation.Route
    private let endpoint: Endpoint
    private let inviter: EncryptionAccount
    private let couple: UUID
    private let context: Data?

    init(
        directory: EncryptionDirectory, pair: VerifiedPair, origin: String,
        endpoint: Endpoint, store: EncryptionInvitationStore
    ) throws {
        let local = TypedInvitationStore(store: store)
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let invite = directory.privateInvite, let route = invite.typed, route.failed != true,
              let entry = try local.read(invite.id),
              let expiry = try? Date(invite.expiresAt, strategy: format),
              entry.binding.accountHash == pair.own.transcript.transcriptHash,
              entry.binding.inviter == invite.inviterID, entry.binding.slot == route.id,
              entry.binding.device == endpoint.keys.id, entry.binding.expiresAt <= expiry,
              expiry.timeIntervalSince(entry.binding.expiresAt) < 1, !origin.isEmpty else {
            throw ContentProtectionError.unverified
        }
        let joining = entry.binding.role == .joiner
        let issuer = joining ? pair.peer : pair.own
        let recipient = joining ? pair.own : pair.peer
        guard issuer.userID == invite.inviterID, recipient.userID == invite.joinerID,
              joining || route.inviterDeviceID == endpoint.keys.id,
              !joining || route.joinerDeviceID == nil || route.joinerDeviceID == endpoint.keys.id else {
            throw ContentProtectionError.wrongContext
        }
        try store.observe(invite.id, couple: pair.coupleID, expiresAt: entry.binding.expiresAt)
        self.store = local
        self.entry = entry
        self.route = route
        self.endpoint = endpoint
        self.inviter = issuer
        self.couple = pair.coupleID
        context = try Self.context(
            entry, route: route, directory: directory, pair: pair, origin: origin
        )
    }

    private static func context(
        _ entry: TypedInvitation, route: TypedInvitation.Route,
        directory: EncryptionDirectory, pair: VerifiedPair, origin: String
    ) throws -> Data? {
        guard let partner = directory.partner else { throw ContentProtectionError.wrongContext }
        let joining = entry.binding.role == .joiner
        let issuer = joining ? pair.peer : pair.own
        let recipient = joining ? pair.own : pair.peer
        let source = try (joining ? partner : directory.account).device(route.inviterDeviceID)
        _ = try source.verified(under: issuer)
        guard let targetID = joining ? entry.binding.device : route.joinerDeviceID else {
            guard route.offer == nil, route.reply == nil, route.confirmation == nil, pair.active == nil else {
                throw ContentProtectionError.wrongContext
            }
            return nil
        }
        let target = try (joining ? directory.account : partner).device(targetID)
        _ = try target.verified(under: recipient)
        guard source.id != target.id, (route.offer == nil) == (route.joinerDeviceID == nil),
              route.reply == nil || route.offer != nil, route.confirmation == nil || route.reply != nil,
              pair.active == nil || route.confirmation != nil else {
            throw ContentProtectionError.wrongContext
        }
        // Only fixed-width hashes, ids, versioned role labels, an integer
        // expiry and the public lookup appear here. The secret is CPace's PRS.
        let parts = [
            "paeonia.cpace1", origin.transcriptHash, entry.binding.invite.encryptionID, route.id.encryptionID,
            entry.code.locator, String(entry.binding.expires), pair.coupleID.encryptionID, "1", "-",
            "joiner", recipient.transcript.transcriptHash, target.transcript.transcriptHash,
            "inviter", issuer.transcript.transcriptHash, source.transcript.transcriptHash
        ]
        return Data(SHA256.hash(data: Data(parts.joined(separator: ".").utf8)))
    }

    func next() throws -> Progress {
        // A reported failure is final. When the service withholds the report
        // and shows an earlier route, the same signed report goes out again.
        if try store.reportedFailure(entry) { return try send(.fail) }
        guard let context else { return .waiting }
        try store.bind(entry, context: context)
        do {
            switch entry.binding.role {
            case .joiner: return try join(context)
            case .inviter: return try respond(context)
            }
        } catch ContentProtectionError.unverified {
            // A wrong code must also end the other phone's wait. No second
            // password is tried with the same offer, even if the service rewinds.
            return try send(.fail)
        }
    }

    private func join(_ context: Data) throws -> Progress {
        let first = try entry.exchange(context: context, session: entry.session)
        let offer = entry.session + first.packet
        guard let stored = route.offer else { return try send(.offer, offer) }
        guard stored == offer else { throw ContentProtectionError.conflictingRevision }
        guard let reply = route.reply else { return .waiting }
        guard reply.count == 96 else { throw ContentProtectionError.malformed }
        try store.bind(entry, context: context, peer: reply)
        let result = try entry.exchange(
            context: context, session: entry.session,
            peer: reply.prefix(32), tag: reply.suffix(64)
        )
        guard let tag = result.confirmation else { throw ContentProtectionError.unverified }
        guard let stored = route.confirmation else { return try send(.confirmation, tag) }
        guard stored == tag else { throw ContentProtectionError.conflictingRevision }
        return try .verified(result.credential(entry, inviter: inviter))
    }

    private func respond(_ context: Data) throws -> Progress {
        guard let offer = route.offer, offer.count == 48 else { throw ContentProtectionError.malformed }
        try store.bind(entry, context: context, peer: offer)
        if let tag = route.confirmation {
            guard tag.count == 64 else { throw ContentProtectionError.malformed }
            try store.bind(entry, context: context, peer: offer + tag, final: true)
        }
        let result = try entry.exchange(
            context: context, session: offer.prefix(16),
            peer: offer.suffix(32), tag: route.confirmation
        )
        guard let tag = result.confirmation else { throw ContentProtectionError.unverified }
        let reply = result.packet + tag
        guard let stored = route.reply else { return try send(.reply, reply) }
        guard stored == reply else { throw ContentProtectionError.conflictingRevision }
        guard route.confirmation != nil else { return .waiting }
        return try .verified(result.credential(entry, inviter: inviter))
    }

    private func send(_ step: Frame.Step, _ data: Data? = nil) throws -> Progress {
        var message = Frame(
            coupleID: couple, inviteID: entry.binding.invite, id: route.id, deviceID: endpoint.keys.id,
            step: step, packet: data?.base64EncodedString() ?? "-", signature: Data()
        )
        message.signature = try message.transcript.signed(by: endpoint.keys.signing)
        return try .publish(store.reserve(message, invitation: entry))
    }
}
