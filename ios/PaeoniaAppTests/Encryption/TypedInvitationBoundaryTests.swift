import Foundation
import Testing
@testable import PaeoniaApp

/// The C call takes fixed-size buffers without lengths. Swift refuses every
/// other length before the call, and a phone never answers a malformed packet.
struct TypedInvitationBoundaryTests {
    enum Field: CaseIterable, Sendable {
        case context, password, session, randomness, peer, tag

        var size: Int {
            switch self {
            case .context, .peer: 32
            case .password: 6
            case .session: 16
            case .randomness, .tag: 64
            }
        }
    }

    @Test(arguments: Field.allCases, [-1, 1, 0])
    func everyOtherLengthIsRefusedBeforeTheBridge(field: Field, change: Int) throws {
        let peer = try TypedInvitation.Negotiation(
            role: .inviter, context: TypedInvitationAttacker.bytes(32),
            password: TypedInvitationAttacker.guess, session: TypedInvitationAttacker.bytes(16),
            randomness: TypedInvitationAttacker.bytes(64), peer: nil, tag: nil
        ).packet
        func value(_ name: Field, length: Int? = nil) -> Data {
            let count = length ?? name.size
            switch name {
            case .password: return Data(repeating: UInt8(ascii: "A"), count: count)
            case .peer: return count == 32 ? peer : Data((peer + peer).prefix(count))
            default: return TypedInvitationAttacker.bytes(count)
            }
        }
        func attempt(_ wrong: Field?, length: Int) throws {
            func input(_ name: Field) -> Data { value(name, length: name == wrong ? length : nil) }
            _ = try TypedInvitation.Negotiation(
                role: .joiner, context: input(.context), password: input(.password), session: input(.session),
                randomness: input(.randomness), peer: input(.peer), tag: input(.tag)
            )
        }
        // With every length right, the call reaches the bridge and refuses the tag.
        #expect(throws: ContentProtectionError.unverified) { try attempt(nil, length: 0) }
        let length = change == 0 ? 0 : field.size + change
        #expect(throws: ContentProtectionError.malformed) { try attempt(field, length: length) }
    }

    @Test func aTagWithoutAPacketIsRefusedBeforeTheBridge() {
        #expect(throws: ContentProtectionError.malformed) {
            try TypedInvitation.Negotiation(
                role: .joiner, context: TypedInvitationAttacker.bytes(32), password: TypedInvitationAttacker.guess,
                session: TypedInvitationAttacker.bytes(16), randomness: TypedInvitationAttacker.bytes(64),
                peer: nil, tag: TypedInvitationAttacker.bytes(64)
            )
        }
    }

    enum Packet: CaseIterable, Sendable {
        case shortOffer, longOffer, shortReply, longReply, shortConfirmation, longConfirmation
    }

    /// One byte missing or one byte too many, placed where only the length
    /// check can notice it. The phone that reads it stops without answering.
    @Test(arguments: Packet.allCases)
    func aPacketOfTheWrongLengthStopsTheReader(packet: Packet) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let offer = try await scenario.send(.offer, from: phones.bob)
        try await scenario.deliver(offer)
        let reader: RestorePhone
        switch packet {
        case .shortOffer, .longOffer:
            try await scenario.rewrite { $0.offer = Self.resized($0.offer, at: 16, grow: packet == .longOffer) }
            reader = phones.alice
        case .shortReply, .longReply:
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await scenario.rewrite { $0.reply = Self.resized($0.reply, at: 32, grow: packet == .longReply) }
            reader = phones.bob
        case .shortConfirmation, .longConfirmation:
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await scenario.deliver(scenario.send(.confirmation, from: phones.bob))
            try await scenario.rewrite {
                $0.confirmation = Self.resized($0.confirmation, at: 0, grow: packet == .longConfirmation)
            }
            reader = phones.alice
        }
        try await scenario.expectManual(reader)
        let other = try await (reader.user == phones.alice.user ? phones.bob : phones.alice).resolve()
        #expect(other.session?.identity.epochID == nil)
    }

    private static func resized(_ data: Data?, at index: Int, grow: Bool) -> Data? {
        guard var data else { return nil }
        if grow { data.insert(0x5A, at: data.startIndex + index) } else { data.remove(at: data.startIndex + index) }
        return data
    }

    enum Point: CaseIterable, Sendable { case identity, negative, fieldOrder }

    /// The service swaps the peer's point for the identity or a non-canonical
    /// encoding. The phone reports a failure, which ends the other wait too.
    @Test(arguments: Point.allCases, [false, true])
    func aDegeneratePeerPointEndsBothWaits(point: Point, onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let offer = try await scenario.send(.offer, from: phones.bob)
        let real = try #require(Data(base64Encoded: offer.packet)).suffix(32)
        var forged: Data
        switch point {
        case .identity: forged = Data(count: 32)
        case .negative: forged = Data(real); forged[0] |= 1
        case .fieldOrder: forged = Data([0xED] + [UInt8](repeating: 0xFF, count: 30) + [0x7F])
        }
        if onInviter {
            let session = try #require(Data(base64Encoded: offer.packet)).prefix(16)
            try await scenario.inject(.offer, session + forged, from: scenario.device(of: phones.bob))
            try await scenario.deliver(scenario.send(.fail, from: phones.alice))
        } else {
            try await scenario.deliver(offer)
            let answer = try await scenario.send(.reply, from: phones.alice)
            let reply = try #require(Data(base64Encoded: answer.packet))
            try await scenario.inject(.reply, forged + reply.suffix(64), from: scenario.device(of: phones.alice))
            try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        }
        try await scenario.expectBothManual()
    }
}
