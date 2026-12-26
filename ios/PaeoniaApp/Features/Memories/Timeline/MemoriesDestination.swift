import Foundation

/// A memory's screen on the Memories tab, or a Guess my spot round's. Only a tap on a memory's timeline
/// card zooms the screen out of the card. A link opens it where the card may not exist yet, and a zoom
/// with no card to go back into takes away the swipe back.
struct MemoriesDestination: Hashable {
    let id: UUID
    let kind: MemoryMapEntryKind
    let zoomsFromCard: Bool

    var memoryID: UUID? { kind == .memory ? id : nil }

    init(memoryID: UUID, zoomsFromCard: Bool = false) {
        id = memoryID
        kind = .memory
        self.zoomsFromCard = zoomsFromCard
    }

    init(roundID: UUID) {
        id = roundID
        kind = .guessMySpotRound
        zoomsFromCard = false
    }
}
