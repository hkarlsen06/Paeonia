import Foundation

/// Orders the writes of each chat's newest messages and of its rounds. A live write and a
/// purge beat every one-shot read that started before them, and a read that started later
/// beats one that started earlier. Messages carry no version that changes with every edit,
/// reaction and delete, so the order of the writes is what tells the newer copy.
nonisolated struct ThreadChatFetchOrder {
    enum Feed: Hashable {
        case messages(ownerUserID: UUID, subjectID: UUID)
        case rounds(ownerUserID: UUID, subjectID: UUID)
    }

    private var lastTicket = 0
    private var lastPurge = 0
    private var lastWrite: [Feed: Int] = [:]

    mutating func ticket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    mutating func overrideFetches(of feed: Feed) {
        lastWrite[feed] = ticket()
    }

    mutating func purge() {
        lastPurge = ticket()
        lastWrite = [:]
    }

    mutating func acceptFetch(_ ticket: Int, of feed: Feed) -> Bool {
        guard ticket > max(lastPurge, lastWrite[feed, default: 0]) else { return false }
        lastWrite[feed] = ticket
        return true
    }
}

extension FileThreadChatCache {
    @discardableResult
    func saveLiveMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool {
        guard generation == purgeGeneration() else { return false }
        fetchOrder.overrideFetches(of: .messages(ownerUserID: ownerUserID, subjectID: subjectID))
        saveMessages(messages, ownerUserID: ownerUserID, subjectID: subjectID)
        return true
    }

    func beginFetch() -> Int {
        fetchOrder.ticket()
    }

    @discardableResult
    func mergeFetchedMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID,
        ticket: Int
    ) -> Bool {
        guard fetchOrder.acceptFetch(ticket, of: .messages(ownerUserID: ownerUserID, subjectID: subjectID))
        else { return false }
        let cached = self.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        saveMessages(
            ThreadChatMessage.keepingNewerCached(messages, cached: cached),
            ownerUserID: ownerUserID,
            subjectID: subjectID
        )
        return true
    }

    @discardableResult
    func saveLiveRounds(
        _ rounds: DailyQuestionChatRoundsRow,
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool {
        guard generation == purgeGeneration() else { return false }
        fetchOrder.overrideFetches(of: .rounds(ownerUserID: ownerUserID, subjectID: subjectID))
        updateSubject(ownerUserID, subjectID.uuidString) { $0.rounds = rounds }
        return true
    }

    @discardableResult
    func saveFetchedRounds(
        _ rounds: DailyQuestionChatRoundsRow,
        ownerUserID: UUID,
        subjectID: UUID,
        ticket: Int
    ) -> Bool {
        guard fetchOrder.acceptFetch(ticket, of: .rounds(ownerUserID: ownerUserID, subjectID: subjectID))
        else { return false }
        updateSubject(ownerUserID, subjectID.uuidString) { $0.rounds = rounds }
        return true
    }
}
