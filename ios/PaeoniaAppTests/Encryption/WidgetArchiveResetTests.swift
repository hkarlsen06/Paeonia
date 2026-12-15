import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

struct WidgetArchiveResetTests {
    @Test func receivedDrawingAndItsProjectionsDisappearAndAnOldPublicationCannotReturn() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let environment = fixture.environment
        let service = fixture.service
        try await service.saveDrawing(
            fixture.payload.drawingData, canvasSize: CGSize(width: 300, height: 300),
            authorName: "Previous author", createdAt: Date()
        )
        let details = environment.url(relativePath: WidgetPrivateDetails.path)
        try WidgetProjection.write(Data("details".utf8), to: details, in: environment.containerURL)
        let staged = environment.canonicalURL.deletingLastPathComponent()
            .appending(path: ".current.pkdrawing.\(UUID().uuidString).staged")
        try fixture.payload.drawingData.write(to: staged)
        let ticket = await service.capturePublicationTicket(for: fixture.payload)
        let keys = WidgetProjectionKeychain.previews(in: environment.containerURL)
        _ = try keys.read()
        #expect(await service.loadSavedDrawing() == fixture.payload.drawingData)

        try await fixture.reset()
        #expect(await service.loadSavedDrawing() == nil)
        #expect(!FileManager.default.fileExists(atPath: environment.canonicalURL.path))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        for path in WidgetPreviewFiles.privatePaths {
            #expect(!FileManager.default.fileExists(atPath: environment.url(relativePath: path).path))
        }
        #expect(throws: (any Error).self) { try keys.read() }
        await #expect(throws: CancellationError.self) { try await service.checkPublicationTicket(ticket) }
        try await fixture.reset()
    }

    @Test(arguments: [false, true])
    func verifiedUnsentDrawingKeepsOnlyThePrivateCopyAndItsSend(_ firstDay: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let owner = firstDay ? WidgetUploadOwner(welcomeUserID: fixture.user) : fixture.paired
        try fixture.mark(owner: owner, firstDay: firstDay)
        let pending = try #require(fixture.pending.pendingSnapshot)
        try await fixture.reset()

        #expect(await fixture.service.loadSavedDrawing() == fixture.payload.drawingData)
        #expect(!(await fixture.service.isShowingSavedDrawing()))
        #expect(fixture.pending.pendingSnapshot == pending)
    }

    enum InvalidOwner: CaseIterable {
        case missing, unreadable, otherUser, otherCouple, otherInviter
    }

    @Test(arguments: InvalidOwner.allCases)
    func ambiguousSendStopsAdmissionWithoutLosingUnsentBytes(_ kind: InvalidOwner) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        switch kind {
        case .missing:
            try fixture.mark(owner: nil, firstDay: true)
        case .unreadable:
            fixture.defaults.set(Data([0]), forKey: fixture.marker)
        case .otherUser:
            try fixture.mark(owner: WidgetUploadOwner(fixture.pair.session(for: fixture.pair.bob).identity))
        case .otherCouple:
            let other = EncryptionFixture.Pair().session(for: fixture.pair.alice)
            try fixture.mark(owner: WidgetUploadOwner(other.identity))
        case .otherInviter:
            try fixture.mark(owner: WidgetUploadOwner(welcomeUserID: UUID()), firstDay: true)
        }
        await #expect(throws: WidgetCanvasError.unclaimedPendingDrawing) { try await fixture.reset() }
        #expect(fixture.pending.hasPending)
        #expect(try Data(contentsOf: fixture.environment.canonicalURL) == fixture.payload.drawingData)
    }

    @Test func unrelatedMarkerCannotKeepAnotherDrawingVisible() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.mark(owner: fixture.paired)
        let other = WidgetCanvasServiceTests().makeNonEmptyDrawing(offset: 5).dataRepresentation()
        try other.write(to: fixture.environment.canonicalURL)
        try await fixture.reset()
        #expect(await fixture.service.loadSavedDrawing() == nil)
        #expect(fixture.pending.hasPending)
    }

    private struct Fixture {
        let pair = EncryptionFixture.Pair()
        let environment = WidgetCanvasTestEnvironment()
        let marker = UUID().uuidString
        let suite = UUID().uuidString
        let defaults: UserDefaults
        let pending: WidgetPendingUploadStore
        let service: WidgetCanvasService
        let payload: WidgetDrawingUploadPayload
        var user: UUID { pair.alice.id }
        var paired: WidgetUploadOwner { WidgetUploadOwner(pair.session(for: pair.alice).identity) }

        init() throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            pending = WidgetPendingUploadStore(defaults: defaults, key: marker)
            service = environment.makeService(sharedDefaults: defaults)
            let bytes = WidgetCanvasServiceTests().makeNonEmptyDrawing().dataRepresentation()
            payload = WidgetDrawingUploadPayload(
                drawingData: bytes, canvasSide: 300, strokeCount: 1, pointCount: 2,
                bounds: CGRect(x: 0, y: 0, width: 10, height: 10), accessibilityText: "Pending description"
            )
            try FileManager.default.createDirectory(
                at: environment.canonicalURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try bytes.write(to: environment.canonicalURL)
        }

        func cleanUp() {
            pending.clearAll()
            defaults.removePersistentDomain(forName: suite)
            try? WidgetProjectionKeychain.previews(in: environment.containerURL).remove()
            try? FileManager.default.removeItem(at: environment.containerURL.deletingLastPathComponent())
        }

        func mark(owner: WidgetUploadOwner?, firstDay: Bool = false) throws {
            try pending.markPending(
                payload, contentHash: WidgetCanvasUploadService.sha256Hex(of: payload.drawingData),
                isFirstDay: firstDay, uploadOwner: owner
            )
        }

        func reset() async throws {
            try await service.resetArchiveProjection(owner: user, couple: pair.couple, pendingStore: pending)
        }
    }
}
