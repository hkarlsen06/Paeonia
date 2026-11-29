import Foundation

/// A memory's screen on the Memories tab. Only a tap on its timeline card zooms the screen out of
/// the card. A link opens it where the card may not exist yet, and a zoom with no card to go back
/// into takes away the swipe back.
struct MemoriesDestination: Hashable {
    let memoryID: UUID
    var zoomsFromCard = false
}
