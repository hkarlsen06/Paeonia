import Foundation

/// How far one person got through the first day sequence of one couple, saved on
/// this phone so an app kill resumes where it stopped.
nonisolated struct PostPairingProgress: Codable, Equatable, Sendable {
    /// The partner's drawing was unwrapped, so its replay never plays again.
    var openedGift = false
    /// A drawing went back, so the gift never shows again.
    var drewBack = false
    /// The sequence is over and never shows again for this couple.
    var isFinished = false
    /// The gift the person chose to answer later. Kept by ID so Us can still
    /// show the original after a newer drawing replaces it on the widget.
    var deferredGiftRevisionID: UUID?
}
