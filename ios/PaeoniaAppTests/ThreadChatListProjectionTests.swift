import Foundation
import Testing
@testable import PaeoniaApp

extension ThreadChatProjection {
    /// The rows as the list shows them, oldest first: the days and the rows in each day, reversed.
    var sectionIDsOldestFirst: [String] {
        sections.reversed().flatMap { $0.items.reversed().map(\.id) }
    }
}

/// What the chat list draws from: its days, and which row redraws when something changes.
@MainActor
struct ThreadChatListProjectionTests {
    private let me = UUID()
    private let partner = UUID()
    private let subject = UUID()

    private func message(
        _ sender: UUID, at seconds: TimeInterval, body: String = "Hi", delivery: ThreadChatDelivery = .sent
    ) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: subject, senderUserID: sender, body: body,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000 + seconds), clientOperationID: nil,
            delivery: delivery
        )
    }

    private func input(
        _ messages: [ThreadChatMessage],
        partnerName: String = "Oda",
        reactions: [ThreadChatItemID: [EmojiReaction]] = [:]
    ) -> ThreadChatProjection.Input {
        ThreadChatProjection.Input(
            rounds: [], messages: messages, currentUserID: me, partnerName: partnerName, youName: "You",
            reactions: reactions
        )
    }

    private func versions(_ sections: [ThreadChatListSection]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: sections.flatMap(\.items).map { ($0.id, $0.version) })
    }

    @Test func daysComeNewestFirstWithTheNewestRowFirstInEachDay() {
        let day: TimeInterval = 86_400
        let first = message(me, at: 0)
        let second = message(partner, at: 60)
        let third = message(me, at: 3 * day)
        let projection = ThreadChatProjection.make(input: input([first, second, third]))

        #expect(projection.sections.count == 2)
        #expect(projection.sections.map(\.day) == projection.sections.map(\.day).sorted(by: >))
        #expect(projection.sections.map { $0.items.map(\.id) } == [
            [ThreadChatProjection.rowID(for: third)],
            [ThreadChatProjection.rowID(for: second), ThreadChatProjection.rowID(for: first)],
        ])
        #expect(projection.rowIDs == [first, second, third].map(ThreadChatProjection.rowID(for:)))
        #expect(projection.sectionIDsOldestFirst == projection.rowIDs)
    }

    @Test func aRefusedDeletionRedrawsTheExistingNote() throws {
        let pending = message(me, at: 0).takenBack
        var refused = pending
        refused.deleteRefused = true
        let id = ThreadChatProjection.rowID(for: pending)
        let before = versions(ThreadChatProjection.make(input: input([pending])).sections)
        let after = versions(ThreadChatProjection.make(input: input([refused])).sections)

        let pendingVersion = try #require(before[id])
        let refusedVersion = try #require(after[id])
        #expect(pendingVersion != refusedVersion)
    }

    @Test func aRowRedrawsWhenSomethingItDrawsChangesAndOtherRowsDoNot() throws {
        let mine = message(me, at: 0, body: "Mine")
        let theirs = message(partner, at: 60, body: "Theirs")
        let mineID = ThreadChatProjection.rowID(for: mine)
        let theirsID = ThreadChatProjection.rowID(for: theirs)
        let before = versions(ThreadChatProjection.make(input: input([mine, theirs])).sections)

        #expect(before == versions(ThreadChatProjection.make(input: input([mine, theirs])).sections))

        var edited = mine
        edited.editedAt = mine.createdAt
        let afterEdit = versions(ThreadChatProjection.make(input: input([edited, theirs])).sections)
        #expect(afterEdit[mineID] != before[mineID])
        #expect(afterEdit[theirsID] == before[theirsID])

        var unsent = theirs
        unsent.delivery = .sending
        let afterUnsent = versions(ThreadChatProjection.make(input: input([mine, unsent])).sections)
        #expect(afterUnsent[theirsID] != before[theirsID])
        #expect(afterUnsent[mineID] == before[mineID])

        let reaction = EmojiReaction(userID: me, emoji: "❤️")
        let afterReaction = versions(ThreadChatProjection.make(
            input: input([mine, theirs], reactions: [.message(theirs.id): [reaction]])).sections)
        #expect(afterReaction[theirsID] != before[theirsID])
        #expect(afterReaction[mineID] == before[mineID])

        // A nickname the person gives their partner redraws the partner's rows only.
        let renamed = ThreadChatProjection.make(input: input([mine, theirs], partnerName: "Odie"))
        let afterRename = versions(renamed.sections)
        #expect(afterRename[theirsID] != before[theirsID])
        #expect(afterRename[mineID] == before[mineID])
    }

    @Test func aCorrectedPhotoDescriptionRedrawsOnlyItsMessage() {
        var photo = message(partner, at: 0, body: "")
        photo.attachments = [.init(kind: .photo, mediaAssetID: UUID(), accessibilityText: "A tree")]
        let other = message(me, at: 60)
        let before = versions(ThreadChatProjection.make(input: input([photo, other])).sections)
        photo.attachments?[0].accessibilityText = "An apple tree"
        let after = versions(ThreadChatProjection.make(input: input([photo, other])).sections)
        let id = ThreadChatProjection.rowID(for: photo)
        #expect(before[id] != after[id])
        #expect(before[ThreadChatProjection.rowID(for: other)] == after[ThreadChatProjection.rowID(for: other)])
    }

    @Test func aHighlightChangesOnlyThatRowsVersion() throws {
        let rows = [message(me, at: 0), message(partner, at: 60), message(me, at: 120)]
        let ids = rows.map(ThreadChatProjection.rowID(for:))
        let projection = ThreadChatProjection.make(input: input(rows))
        let plain = versions(projection.sections)

        #expect(projection.highlightedSections(nil, revealing: nil) == projection.sections)

        let highlighted = projection.highlightedSections(ids[1])
        #expect(highlighted.map(\.day) == projection.sections.map(\.day))
        #expect(highlighted.map { $0.items.map(\.id) } == projection.sections.map { $0.items.map(\.id) })
        let marked = versions(highlighted)
        #expect(marked[ids[1]] != plain[ids[1]])
        #expect(marked[ids[0]] == plain[ids[0]])
        #expect(marked[ids[2]] == plain[ids[2]])

        // Revealing a row marks it differently from highlighting it, and both can show at once.
        let revealed = versions(projection.highlightedSections(nil, revealing: ids[1]))
        #expect(revealed[ids[1]] != plain[ids[1]])
        #expect(revealed[ids[1]] != marked[ids[1]])
        let both = versions(projection.highlightedSections(ids[0], revealing: ids[2]))
        #expect(both[ids[0]] != plain[ids[0]])
        #expect(both[ids[2]] != plain[ids[2]])
        #expect(both[ids[1]] == plain[ids[1]])
    }
}
