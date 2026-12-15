import Foundation
import Testing
@testable import PaeoniaApp

struct EncryptedMediaScopeTests {
    @Test func aWidgetThumbnailBelongsToTheReaderAuthorAndRevisionThatProducedIt() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let author = try alice.requireIdentity().userID
        let drawing = WidgetDrawingReference(revisionID: UUID(), mediaAssetID: UUID(), authorUserID: author)
        let scope = try #require(drawing.scope)
        let key = try #require(scope.cacheID(for: drawing.mediaAssetID, encryption: alice))
        #expect(scope.cacheID(for: drawing.mediaAssetID, encryption: bob) != key)
        #expect(scope.cacheID(for: UUID(), encryption: alice) != key)
        let other = DrawingMediaScope(purpose: scope.purpose, parentID: UUID(), authorID: author)
        #expect(other.cacheID(for: drawing.mediaAssetID, encryption: alice) != key)
        let unrelated = DrawingMediaScope(purpose: scope.purpose, parentID: drawing.revisionID, authorID: UUID())
        #expect(unrelated.cacheID(for: drawing.mediaAssetID, encryption: alice) == nil)
        alice.lock()
        #expect(scope.cacheID(for: drawing.mediaAssetID, encryption: alice) == nil)
    }

    @Test func aStripIsNeverAFullDrawingEvenIfTheSameIDIsAlreadyCached() async throws {
        let stub = try MediaUploadStub()
        let sender = LiveGameDrawingTransfer(client: try stub.makeClient(), isSignedIn: { true })
        let receiver = try stub.makeClient(as: stub.bob)
        let transfer = LiveGameDrawingTransfer(client: receiver, isSignedIn: { true })
        let partID = UUID()
        let parent = GameUploadParent(
            kind: "exquisite_corpse_part", id: partID, purpose: "exquisite_corpse_strip", gameID: UUID()
        )
        let id = try await sender.uploadDrawing(
            Data(repeating: 43, count: 1_024), parent: parent, coupleID: stub.coupleID,
            reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
        )
        let strip = GameDrawingUse.corpseStrip(partID: partID, drawerID: stub.ownerUserID)
        let link = try #require(try await receiver.authorizedMedia(for: id, use: .gameDrawing(strip)))
        #expect(link.reference.item.purpose == parent.purpose)
        let cacheID = try #require(transfer.cacheID(for: id, use: strip))
        #expect(sender.cacheID(for: id, use: strip) != cacheID)
        let otherUses: [GameDrawingUse] = [
            .drawAndGuess(roundID: partID, drawerID: stub.ownerUserID),
            .corpseDrawing(partID: partID, drawerID: stub.ownerUserID),
            .corpseStrip(partID: UUID(), drawerID: stub.ownerUserID),
            .corpseStrip(partID: partID, drawerID: UUID())
        ]
        for use in otherUses {
            #expect(transfer.cacheID(for: id, use: use) != cacheID)
            await #expect(throws: ContentProtectionError.wrongContext) {
                try await receiver.authorizedMedia(for: id, use: .gameDrawing(use))
            }
        }
        stub.bob.lock()
        #expect(transfer.cacheID(for: id, use: strip) == nil)
    }

    @Test func privateFirstDayDrawingNeedsAnOwnerGrantAndReusesTheOriginalFile() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: try alice.requireIdentity().userID, parentID: UUID(),
            reserveOperationID: UUID(), purpose: "widget_drawing_payload", mediaType: "drawing_payload"
        )
        let data = Data(repeating: 51, count: 30_000)
        let personal = try EncryptedMedia.seal(
            data, metadata: .init(mimeType: "application/octet-stream", fileExtension: "pkdrawing"),
            item: item, audience: .personal, encryption: alice
        )
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(personal.data, reference: personal.reference, encryption: bob)
        }
        #expect(throws: (any Error).self) {
            try EncryptedMedia.transfer(personal.reference, encryption: bob)
        }
        let grant = try EncryptedMedia.transfer(personal.reference, encryption: alice)
        #expect(try EncryptedMedia.transfer(personal.reference, encryption: alice) == grant)
        let shared = EncryptedMediaReference(
            item: item, byteSize: personal.reference.byteSize, sha256: personal.reference.sha256,
            encryptedDescriptor: grant
        )
        #expect(try EncryptedMedia.open(personal.data, reference: shared, encryption: bob) == data)
        #expect(throws: (any Error).self) { try EncryptedMedia.transfer(shared, encryption: alice) }
    }

    @Test func geometryAndAlternativeAreBoundToTheDrawingAndItsAuthor() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let scope = SealedWidgetBounds.Scope(
            mediaID: UUID(), revisionID: UUID(), author: try alice.requireIdentity().userID, personal: false
        )
        let geometry = WidgetDrawingGeometry(
            x: 1, y: 2, width: 110, height: 120, canvasSide: 480, strokeCount: 14, pointCount: 120
        )
        let bounds = try SealedWidgetBounds.seal(
            geometry, description: "secret-drawing", scope: scope, operation: UUID(), encryption: alice
        )
        let bytes = try JSONEncoder().encode(bounds)
        #expect(!bytes.contains(Data("secret-drawing".utf8)))
        #expect(!bytes.contains(Data("strokeCount".utf8)))
        let original = try bounds.open(scope: scope, encryption: bob)
        #expect(original.geometry == geometry)
        #expect(original.description == "secret-drawing")
        let wrong: [SealedWidgetBounds.Scope] = [
            .init(mediaID: UUID(), revisionID: scope.revisionID, author: scope.author, personal: false),
            .init(mediaID: scope.mediaID, revisionID: UUID(), author: scope.author, personal: false),
            .init(mediaID: scope.mediaID, revisionID: scope.revisionID, author: UUID(), personal: false),
            .init(mediaID: scope.mediaID, revisionID: scope.revisionID, author: scope.author, personal: true)
        ]
        for changed in wrong {
            #expect(throws: (any Error).self) { try bounds.open(scope: changed, encryption: bob) }
        }
    }

    @Test func checkPixelsAndFormatBeforeRendering() throws {
        let (alice, _) = try EncryptionFixture.makePair()
        let item = try EncryptedMediaTests.story(alice)
        let photo = try EncryptedMediaTests.photo()
        for metadata in [
            EncryptedMediaMetadata(mimeType: "image/jpeg", fileExtension: "jpg", width: Int.max, height: 10),
            EncryptedMediaMetadata(mimeType: "image/jpeg", fileExtension: "jpg", width: 10, height: 20),
            EncryptedMediaMetadata(mimeType: "image/png", fileExtension: "png", width: 20, height: 10),
            EncryptedMediaMetadata(mimeType: "image/gif", fileExtension: "gif", width: 20, height: 10),
            EncryptedMediaMetadata(mimeType: "image/jpeg", fileExtension: "../jpg", width: 20, height: 10)
        ] {
            #expect(throws: ContentProtectionError.malformed) {
                try EncryptedMedia.seal(photo, metadata: metadata, item: item, audience: .shared, encryption: alice)
            }
        }
        #expect(throws: ContentProtectionError.malformed) {
            try EncryptedMedia.seal(
                Data("<html>error</html>".utf8), metadata: EncryptedMediaTests.jpeg,
                item: item, audience: .shared, encryption: alice
            )
        }
    }
}
