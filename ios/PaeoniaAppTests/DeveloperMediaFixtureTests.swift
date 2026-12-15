#if DEBUG
import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

struct DeveloperMediaFixtureTests {
    @MainActor @Test func onlyBundledAttachmentsInTheirOwnSceneResolve() async throws {
        let photos = DeveloperAttachmentPhotos()
        let me = DeveloperScenarioFixture.currentUserID
        let partner = DeveloperScenarioFixture.partnerUserID
        let own = MediaReadContext(.story, parentID: DeveloperAvatarFixture.ownStoryID, authorID: me)
        let theirs = MediaReadContext(.story, parentID: DeveloperAvatarFixture.partnerStoryID, authorID: partner)
        let story = DeveloperAvatarFixture.storyPhoto
        let photo = try #require(await photos.imageData(for: story, context: own))
        #expect(UIImage(data: photo) != nil)
        #expect(await photos.imageData(for: story, context: theirs) == photo)
        let wrong = MediaReadContext(.story, parentID: DeveloperAvatarFixture.partnerStoryID, authorID: me)
        #expect(await photos.imageData(for: story, context: wrong) == nil)
        #expect(await photos.imageData(for: story, context: .init(.memory)) == nil)
        #expect(await photos.imageData(for: UUID(), context: own) == nil)

        for id in [DeveloperMailFixture.waitingLetterID, DeveloperMailFixture.openedLetterID] {
            let letter = MediaReadContext(.letter, parentID: id, authorID: partner)
            #expect(await photos.imageData(for: DeveloperMailFixture.photo, context: letter) == photo)
            #expect(await photos.imageData(for: story, context: letter) == nil)
        }
        for (id, _) in DeveloperCallFixture.cardPhotos {
            let bytes = try #require(await photos.imageData(for: id, context: .init(.memory)))
            #expect(UIImage(data: bytes) != nil)
            #expect(await photos.imageData(for: id, context: theirs) == nil)
        }
    }
}
#endif
