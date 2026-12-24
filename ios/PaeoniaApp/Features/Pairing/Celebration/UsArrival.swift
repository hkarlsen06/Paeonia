import SwiftUI

/// Carries the heart from the pairing celebration into Us, for the person who started the
/// couple. The two portraits tuck in behind the heart, and the ring around it opens into the
/// outline of the things to try. Us is already in place underneath, so nothing on it moves.
///
/// Us is built behind the settled celebration (`prepare`), because building the tabs holds
/// the main thread and Continue would sit there unanswered. Someone faster than that gets
/// the same answer to their tap, and the heart keeps beating until Us is there.
@Observable
final class UsArrival {
    /// What the celebration had on screen at the tap.
    struct Link {
        let currentName: String
        let currentPhoto: UIImage?
        let partnerName: String
        let partnerPhoto: UIImage?
        let partnerGlow: CGFloat
        /// The middle of the heart, in the window.
        let center: CGPoint
    }

    /// The portraits reach the heart. The celebration then leaves behind the plum.
    static let gatherDuration: TimeInterval = 0.3
    static let gather = Animation.spring(duration: gatherDuration, bounce: 0)
    /// The ring sets off at once and lands softly. A spring would still be closing the last
    /// points, across the card's title, with the page already there.
    static let opening = Animation.timingCurve(0.45, 0, 0.2, 1, duration: 0.5)
    /// The page follows as the ring reaches the card.
    static let pageDelay: TimeInterval = 0.28
    static let pageDuration: TimeInterval = 0.4
    static let page = Animation.timingCurve(0.4, 0, 0.6, 1, duration: pageDuration).delay(pageDelay)
    /// When the page around the card can be seen, so it takes touches. A plain fade shows it sooner.
    var pageVisible: Duration { .milliseconds(opensOntoCard ? 300 : 40) }

    /// From building Us behind the celebration until the ring has become the card's outline.
    private(set) var isActive = false
    /// Us is behind the celebration or the plum. It holds its entrance as it does under the
    /// launch screen.
    private(set) var coversTabs = false
    /// From Continue until the ring has landed.
    private(set) var link: Link?
    /// The celebration has gone, and the ring opens once Us is in place.
    private(set) var isHolding = false
    private(set) var isOpen = false
    /// The ring opens onto the card. With Reduce Motion, or without the card, Us fades in instead.
    private(set) var opensOntoCard = false
    /// A finger came down on Us while the ring opened. What is left of the plum fades at once.
    private(set) var isInterrupted = false
    /// Us has its layout, and stands where it opens (`FirstStepsLanding.Place`).
    var tabsAreReady = false
    /// False when Us opens on the partner. The things to try can be out of sight then, so the ring
    /// has no card to open onto. The root sets it with each landing.
    var landsOnCard = true
    /// The things to try, in the window. Nil when Us opens without them.
    var cardFrame: CGRect?
    /// The celebration leaves this right before its button's action runs.
    @ObservationIgnored var offeredLink: Link?

    /// The ring stands in for the card's own outline.
    var drawsOutline: Bool { isActive && !isInterrupted && (!isOpen || opensOntoCard) }

    var isPreparing: Bool { isActive && link == nil && !isHolding }

    func prepare() {
        isActive = true
        coversTabs = true
    }

    /// True when the celebration handed over its heart.
    func leave() -> Bool {
        guard link == nil, let offeredLink else { return false }
        link = offeredLink
        self.offeredLink = nil
        isActive = true
        return true
    }

    func hold() {
        coversTabs = true
        isHolding = true
    }

    func uncoverTabs() {
        coversTabs = false
    }

    func open(reduceMotion: Bool) {
        opensOntoCard = !reduceMotion && cardFrame != nil
        isOpen = true
    }

    func interrupt() {
        guard isOpen else { return }
        isInterrupted = true
    }

    /// The ring has landed. The card's own outline takes over in place.
    func finish() {
        guard isActive else { return }
        isActive = false
        coversTabs = false
        link = nil
        isHolding = false
        isOpen = false
        opensOntoCard = false
        isInterrupted = false
        tabsAreReady = false
        cardFrame = nil
    }
}
