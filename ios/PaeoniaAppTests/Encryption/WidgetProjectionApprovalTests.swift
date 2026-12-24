import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct WidgetProjectionApprovalTests {
    typealias Approval = WidgetProjectionApproval
    private let pair = EncryptionFixture.Pair()
    private let drawing = UUID()
    private let suite: String
    private let container = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let defaults: UserDefaults
    private let image: Data
    private var session: EncryptionSession { pair.session(for: pair.alice) }
    private var drawingURL: URL { container.appending(path: "Widget/current.json") }
    private let preview = "Widget/previews/small-current.png"
    private let staged = "Widget/previews/small-next.png"
    private var visible: Approval.Status {
        .init(status: .approvalPending, activeRevision: drawing)
    }

    init() throws {
        let suite = "widget.approval." + UUID().uuidString
        self.suite = suite
        defaults = try #require(UserDefaults(suiteName: suite))
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        image = try #require(Data(base64Encoded: png))
    }

    @Test func partnerReverificationKeepsOnlyApprovedFilesUntilExplicitDenial() async throws {
        defer { cleanup() }
        try publish()
        let approved = try Approval.read(in: container)
        let parts = approved.proof.components(separatedBy: ".")
        #expect(Array(parts.dropLast()) == [
            "widget1", pair.alice.id.encryptionID, pair.alice.archive.encryptionID, pair.alice.device.encryptionID,
            pair.couple.encryptionID, pair.bob.id.encryptionID, pair.epoch.encryptionID, "widgetProjection:status",
        ])
        let encoded = try #require(parts.last)
        let signatureData = try #require(Data(base64Encoded: encoded))
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: signatureData)
        let header = Data(parts.dropLast().joined(separator: ".").utf8)
        #expect(pair.alice.signing.publicKey.isValidSignature(signature, for: header))
        #expect(!(try Data(contentsOf: container.appending(path: Approval.path))).contains(Data(approved.proof.utf8)))
        try Approval.install(personal(), waiting: true, in: container)
        try await refresh { proof in
            #expect(proof == approved.proof)
            return visible
        }
        #expect(isShowing(drawing))
        #expect(!(try WidgetProjection.read(drawingURL, in: container)).isEmpty)
        #expect(try WidgetProjection.read(container.appending(path: preview), in: container) == image)
        await #expect(throws: URLError.self) {
            try await refresh { _ in throw URLError(.notConnectedToInternet) }
        }
        #expect(isShowing(drawing))
        try await refresh { _ in throw PaeoniaConvexError.server(code: "42501", message: "access denied") }
        #expect(!isShowing(drawing))
        #expect(!FileManager.default.fileExists(atPath: drawingURL.path))
        #expect(!Approval.permitsPreview(in: container, defaults: defaults))
        #expect(throws: (any Error).self) { try WidgetProjectionKeychain.previews(in: container).read() }
    }

    @Test func ownArchiveChangeOrNewMembershipCannotAdoptAnOldPreview() throws {
        defer { cleanup() }
        try publish()
        let saved = try Data(contentsOf: drawingURL)
        try Approval.install(personal(archive: UUID()), waiting: true, in: container)
        #expect(!isShowing(drawing))
        #expect(!Approval.permitsPreview(in: container, defaults: defaults))
        try publish()
        let changed = EncryptionIdentity(
            userID: pair.alice.id, deviceID: pair.alice.device, coupleID: UUID(),
            partnerID: pair.bob.id, epochID: pair.epoch
        )
        let newScope = EncryptionSession(
            identity: changed, archiveID: session.archiveID, archiveKey: session.archiveKey,
            signingKey: session.signingKey, archives: session.archives, epochs: session.epochs, signers: session.signers
        )
        try Approval.install(newScope, waiting: false, in: container)
        #expect(!isShowing(drawing))
        try saved.write(to: drawingURL)
        #expect(throws: (any Error).self) { try WidgetProjection.read(drawingURL, in: container) }
        defaults.set(UUID().uuidString, forKey: Approval.ownerKey)
        #expect(!Approval.permitsPreview(in: container, defaults: defaults))
    }

    @Test func aBusyLockKeepsAnUnchangedApprovalAndRemovesAChangedOne() throws {
        defer { cleanup() }
        try publish()
        let held = try holdLock()
        defer {
            flock(held, LOCK_UN)
            close(held)
        }
        try Approval.install(session, waiting: false, in: container)
        #expect(Approval.permitsPreview(in: container, defaults: defaults))
        #expect(isShowing(drawing))

        try Approval.install(personal(archive: UUID()), waiting: true, in: container)
        #expect(!Approval.permitsPreview(in: container, defaults: defaults))
        #expect(!isShowing(drawing))
    }

    @Test func removalStillWinsWhileWaitingAndAnOlderCheckCannotEraseANewerPublication() async throws {
        defer { cleanup() }
        try publish()
        try await refresh { _ in
            // The app renders new files before taking the metadata lock.
            try WidgetProjection.write(image, to: container.appending(path: staged), in: container)
            return Approval.Status(status: .approvalPending, activeRevision: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: drawingURL.path))
        #expect(!FileManager.default.fileExists(atPath: container.appending(path: preview).path))
        #expect(try WidgetProjection.read(container.appending(path: staged), in: container) == image)

        try publish()
        let next = UUID()
        try await refresh { _ in
            try publishDrawing(next)
            return Approval.Status(status: .approvalPending, activeRevision: nil)
        }
        #expect(isShowing(next))
        try await refresh { _ in Approval.Status(status: .current, activeRevision: nil) }
        #expect(!isShowing(next))
    }

    @Test func pendingDrawingSurvivesOrdinaryRefreshAndOldDenialCannotClearReapproval() async throws {
        defer { cleanup() }
        try publish()
        let original = try Approval.read(in: container)
        defaults.set(Data("{}".utf8), forKey: WidgetPendingPublication.storageKey)
        try await refresh { _ in Approval.Status(status: .current, activeRevision: nil) }
        #expect(!(try WidgetProjection.read(drawingURL, in: container)).isEmpty)
        try await refresh { _ in
            try Approval.install(personal(), waiting: false, in: container)
            try publish()
            throw PaeoniaConvexError.http(status: 403, body: "")
        }
        try original.signedOut(in: container)
        #expect(isShowing(drawing))
        try Approval.read(in: container).signedOut(in: container)
        #expect(!isShowing(drawing))
        #expect(defaults.data(forKey: WidgetPendingPublication.storageKey) != nil)
    }

    @Test func inviterMayShowOnlyTheirOwnDrawingWithoutSendingAPartnerProbe() async throws {
        defer { cleanup() }
        try publish()
        try Approval.install(personal(), waiting: false, in: container)
        #expect(Approval.permitsPreview(in: container, defaults: defaults))
        try await refresh { _ in
            Issue.record("A personal session cannot request relationship status.")
            return visible
        }
        #expect(!isShowing(drawing))
    }

    @Test func changedPrivacyOrOwnerInvalidatesTheInFlightRefresh() async throws {
        defer { cleanup() }
        try publish()
        var current = true
        try await Approval.refresh(in: container, defaults: defaults, current: { current }) { _ in
            current = false
            throw PaeoniaConvexError.server(code: "42501", message: "no access")
        }
        #expect(isShowing(drawing))
        try await refresh { _ in
            defaults.set(UUID().uuidString, forKey: Approval.ownerKey)
            return visible
        }
        #expect(!isShowing(drawing))
        #expect(!FileManager.default.fileExists(atPath: drawingURL.path))
    }

    @Test func directoryRevocationClearsOnlyTheMatchingPartnerAndInstallation() throws {
        defer { cleanup() }
        try publish()
        let stamp = try Approval.read(in: container)
        for unrelated in [pair.session(for: pair.bob).identity, EncryptionIdentity(
            userID: pair.alice.id, deviceID: UUID(), coupleID: pair.couple, partnerID: pair.bob.id, epochID: pair.epoch
        )] {
            try stamp.observe(
                owner: pair.alice.id, session: unrelated, membership: (nil, nil), in: container
            ) { _, _ in false }
        }
        try stamp.observe(
            owner: pair.bob.id, session: nil, membership: (nil, nil), in: container
        ) { _, _ in false }
        try stamp.observe(
            owner: pair.alice.id, session: session.identity, membership: (nil, nil), in: container
        ) { _, _ in nil }
        try stamp.observe(
            owner: pair.alice.id, session: personal().identity,
            membership: (pair.couple, pair.bob.id), in: container
        ) { archive, device in
            #expect(archive == pair.alice.archive && device == pair.alice.device)
            return true
        }
        #expect(isShowing(drawing))
        try stamp.observe(
            owner: pair.alice.id, session: session.identity, membership: (nil, nil), in: container
        ) { _, _ in true }
        #expect(!isShowing(drawing))
        try publish()
        try stamp.observe(
            owner: pair.alice.id, session: session.identity, membership: (nil, nil), in: container
        ) { _, _ in false }
        #expect(isShowing(drawing))
        try Approval.read(in: container).observe(
            owner: pair.alice.id, session: session.identity,
            membership: (pair.couple, pair.bob.id), in: container
        ) { _, _ in false }
        #expect(!isShowing(drawing))
    }

    private func personal(archive: UUID? = nil) -> EncryptionSession {
        EncryptionSession(
            identity: .init(
                userID: pair.alice.id, deviceID: pair.alice.device, coupleID: nil, partnerID: nil, epochID: nil
            ),
            archiveID: archive ?? session.archiveID, archiveKey: session.archiveKey, signingKey: session.signingKey,
            archives: session.archives, epochs: [:], signers: [:]
        )
    }

    private func refresh(_ check: (String) async throws -> Approval.Status) async throws {
        try await Approval.refresh(in: container, defaults: defaults, current: { true }, readStatus: check)
    }

    private func publish() throws {
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        defaults.set(pair.alice.id.uuidString, forKey: Approval.ownerKey)
        try Approval.install(session, waiting: false, in: container)
        try FileManager.default.createDirectory(
            at: container.appending(path: "Widget/previews"), withIntermediateDirectories: true
        )
        try WidgetProjection.write(image, to: container.appending(path: preview), in: container)
        try publishDrawing(drawing)
    }

    private func publishDrawing(_ revision: UUID) throws {
        let payload = WidgetSharePayload(
            revisionID: revision.encryptionID, authorName: nil, createdAt: .now, renderedAt: .now, privacyMode: .normal,
            isRedacted: false, contentHash: "fixture", previews: ["systemSmall": preview], canvasSide: 330
        )
        try WidgetProjection.write(WidgetSharePayload.encoder().encode(payload), to: drawingURL, in: container)
    }

    private func isShowing(_ revision: UUID) -> Bool {
        guard let data = try? WidgetProjection.read(drawingURL, in: container),
              let payload = try? WidgetSharePayload.decoder().decode(WidgetSharePayload.self, from: data)
        else { return false }
        return payload.revisionID == revision.encryptionID
    }

    /// A separate open file description, so the app's own lock attempts find it busy.
    private func holdLock() throws -> Int32 {
        let path = container.appendingPathComponent(".widget-payload.lock").path
        let descriptor = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        try #require(descriptor >= 0)
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return descriptor
    }

    private func cleanup() {
        defaults.removePersistentDomain(forName: suite)
        try? WidgetProjectionKeychain.previews(in: container).remove()
        try? FileManager.default.removeItem(at: container)
    }
}
