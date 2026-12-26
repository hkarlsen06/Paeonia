import Foundation
import Testing
@testable import PaeoniaApp

extension LocalPrivacyPurgeTests {
    /// Signing out and the end of a relationship leave nothing of what this phone remembers about a
    /// hidden letter, the partner's last time zone among it.
    @Test(arguments: everyPurgeScope)
    func everyPurgeForgetsTheVisitsAndThePartnersTimeZone(scope: LocalPrivacyPurgeScope) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let visits = FileVisitsCache(directoryURL: directory.appendingPathComponent("visits"))
        let owner = UUID(), visit = Visit(id: UUID(), startDate: "2027-03-26", endDate: "2027-03-28")
        let goodbye = LetterGoodbye(day: LockScreenCalendarDate(year: 2_027, month: 3, day: 28), visitIDs: [visit.id])
        var state = VisitsLocalState(visits: CoupleVisits(visits: [visit]))
        state.goodbyeNotes = GoodbyeNotes(
            letter: GoodbyeLetter(letterID: UUID(), goodbye: goodbye), partnerZoneID: "Asia/Tokyo"
        )
        await visits.store(state, ownerUserID: owner)
        let fixture = try LivePurgeFixture(widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
                                           memoryMediaURL: directory.appendingPathComponent("memory"),
                                           visitsCache: visits)

        let generation = await visits.purgeGeneration
        #expect(await fixture.purger.purge(ownerUserID: owner, scope: scope) == .completed)
        // A change that was on its way, as for a letter that was just hidden.
        await visits.changeGoodbyeNotes(ownerUserID: owner, ifGeneration: generation) { notes in
            notes.follow(GoodbyeLetter(letterID: UUID(), goodbye: goodbye))
        }
        #expect(await visits.state(ownerUserID: owner) == VisitsLocalState())
        // Nothing is left on disk either.
        let reopened = FileVisitsCache(directoryURL: directory.appendingPathComponent("visits"))
        #expect(await reopened.state(ownerUserID: owner) == VisitsLocalState())
    }
}
