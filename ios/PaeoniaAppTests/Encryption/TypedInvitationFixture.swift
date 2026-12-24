import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// This relay can withhold, replay or rewrite any packet. Only calls
/// to deliver advance the directory. resolve() relaunches each phone.
extension RestorePhone: TypedInvitationRelay {
    var invitationOrigin: String {
        TypedInvitationFixture.deployments.withLock { $0[user] } ?? "https://typed.invalid/"
    }

    func exchange(_ message: TypedInvitation.Message) async throws {
        try await server.append(message)
    }
}

extension RestoreDirectory {
    func append(_ message: TypedInvitation.Message) throws {
        guard !refusesTypedMessages else { throw RestoreError.unexpected }
        typedOutbox.append(message)
    }

    func refuseTypedMessages() { refusesTypedMessages = true }

    func take() throws -> TypedInvitation.Message {
        try #require(typedOutbox.count == 1)
        return typedOutbox.removeFirst()
    }
}

nonisolated struct TypedInvitationFixture {
    typealias Frame = TypedInvitation.Message
    /// What the service shows one phone instead of the shared directory.
    typealias View = @Sendable (inout RestoreSnapshot) throws -> Void
    /// A phone's own deployment, when a test gives it a different one.
    static let deployments = Mutex<[UUID: String]>([:])
    let phones: RestorePair
    let inviter: TypedInvitationStore
    let joiner: TypedInvitationStore
    let preview: EncryptionInvitationStore.Preview
    let slot: UUID
    let code: TypedInvitation.Code
    let staged: TypedInvitation.Code
    let recipient: TypedInvitation.Binding
    let issuer: TypedInvitation.Binding

    init(
        mistyped: Bool = false, expiresIn lifetime: TimeInterval = 600, joinerExpiryShift: TimeInterval = 0
    ) async throws {
        try await self.init(
            on: RestorePair(), locator: "2BCDE4", mistyped: mistyped,
            expiresIn: lifetime, joinerExpiryShift: joinerExpiryShift
        )
    }

    /// A later invitation between the same two phones replaces the earlier route.
    init(
        on devices: RestorePair, locator: String, mistyped: Bool = false,
        expiresIn lifetime: TimeInterval = 600, joinerExpiryShift: TimeInterval = 0
    ) async throws {
        var cleared = await devices.server.state
        cleared.privateInvite = nil
        await devices.server.rewind(cleared)
        let first = try #require(try await devices.alice.resolve().session)
        let second = try #require(try await devices.bob.resolve().session)
        let pair = try await devices.alice.directory().activePair()
        let invite = EncryptionInvitationStore.Preview(
            id: UUID(), code: locator, expiresAt: .now.addingTimeInterval(lifetime), inviterID: devices.alice.user
        )
        let shown = EncryptionInvitationStore.Preview(
            id: invite.id, code: locator, expiresAt: invite.expiresAt.addingTimeInterval(joinerExpiryShift),
            inviterID: invite.inviterID
        )
        let slot = UUID()
        let inviter = TypedInvitationStore(store: EncryptionInvitationStore(devices.alice.storage))
        let joiner = TypedInvitationStore(store: EncryptionInvitationStore(devices.bob.storage))
        let sender = try TypedInvitation.Binding(
            invite, slot: slot, device: first.identity.deviceID, ownerHash: pair.own.transcript.transcriptHash,
            role: .inviter
        )
        let generated = try inviter.issue(sender, locator: invite.code)
        let receiver = try TypedInvitation.Binding(
            shown, slot: slot, device: second.identity.deviceID, ownerHash: pair.peer.transcript.transcriptHash,
            role: .joiner
        )
        let entered = Self.input(generated, changeLast: mistyped)
        let staged = try TypedInvitation.Code(entered)
        try joiner.stage(staged, binding: receiver)
        let route = PrivateInvitationRoute(
            id: invite.id, inviterID: devices.alice.user, joinerID: devices.bob.user,
            expiresAt: invite.expiresAt.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            typed: .init(id: slot, inviterDeviceID: first.identity.deviceID)
        )
        var snapshot = await devices.server.state
        snapshot.privateInvite = route
        await devices.server.rewind(snapshot)
        (phones, self.inviter, self.joiner) = (devices, inviter, joiner)
        (preview, self.slot, code, self.staged, recipient) = (invite, slot, generated, staged, receiver)
        issuer = sender
    }

    private static func input(_ code: TypedInvitation.Code, changeLast: Bool) -> String {
        let value = code.display.replacingOccurrences(of: " ", with: "")
        guard changeLast else { return value }
        return value.dropLast() + (value.last == "0" ? "1" : "0")
    }

    func send(_ step: Frame.Step, from phone: RestorePhone, seeing view: View? = nil) async throws -> Frame {
        let result = try await resolve(phone, seeing: view)
        if step == .fail {
            guard case .verify = result.state.phase else { throw RestoreError.unexpected }
        } else {
            guard case .awaitingConfirmation = result.state.phase else { throw RestoreError.unexpected }
        }
        let current = try #require(result.session)
        try #require(current.identity.epochID == nil)
        try #require(current.identity.partnerID == nil)
        let frame = try await phones.server.take()
        try #require(frame.step == step)
        try #require(frame.deviceID == current.identity.deviceID)
        try #require(frame.id == slot)
        try #require(frame.inviteID == preview.id)
        try frame.transcript.verify(signature: frame.signature, key: current.signingKey.publicKey)
        return frame
    }

    func deliver(_ frame: Frame) async throws {
        var snapshot = await phones.server.state
        let packet = Data(base64Encoded: frame.packet)
        try #require(frame.step == .fail || packet != nil)
        var route = try #require(snapshot.privateInvite?.typed)
        switch frame.step {
        case .offer:
            route.joinerDeviceID = frame.deviceID
            route.offer = packet
        case .reply: route.reply = packet
        case .confirmation: route.confirmation = packet
        case .fail: route.failed = true
        }
        snapshot.privateInvite?.typed = route
        await phones.server.rewind(snapshot)
    }

    /// Shows one phone a forged directory, then puts the shared one back.
    func resolve(_ phone: RestorePhone, seeing view: View?) async throws -> EncryptionResolution {
        guard let view else { return try await phone.resolve() }
        let shared = await phones.server.state
        var forged = shared
        try view(&forged)
        await phones.server.rewind(forged)
        do {
            let result = try await phone.resolve()
            await phones.server.rewind(shared)
            return result
        } catch {
            await phones.server.rewind(shared)
            throw error
        }
    }

    /// `report` is a failure this phone already sent and the service withheld.
    /// It goes out again unchanged, and nothing else does.
    func expectManual(
        _ phone: RestorePhone, seeing view: View? = nil, resending report: Frame? = nil
    ) async throws {
        let result = try await resolve(phone, seeing: view)
        guard case .verify = result.state.phase else { throw RestoreError.unexpected }
        #expect(result.session?.identity.epochID == nil)
        if let report { #expect(try await phones.server.take() == report) }
        #expect(await phones.server.typedOutbox.isEmpty)
        #expect(await phones.server.attempts.isEmpty)
    }
}
