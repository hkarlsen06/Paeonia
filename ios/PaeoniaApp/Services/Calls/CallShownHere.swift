/// How big this phone shows its own cameras as their capture follows it (`CallCameraConditions.shownHere`).
/// Larger applies at once, and smaller only once it has lasted `shrinkDelay`, because each change
/// restarts the camera, so a quick look at another app restarts nothing. With the camera off it goes
/// back to large, because the screen settles its size only a moment after the camera turns on, so
/// turning on starts the camera once.
nonisolated struct CallShownHere: Equatable, Sendable {
    static let shrinkDelay: Duration = .seconds(3)

    /// The size the capture follows.
    private(set) var size: CallShownSize
    /// The size the call screen shows the cameras at now.
    private var shown: CallShownSize
    private var isCameraOn: Bool

    /// A call's media starts at the size the screen already settled.
    init(isCameraOn: Bool, shown: CallShownSize) {
        self.isCameraOn = isCameraOn
        self.shown = shown
        size = shown
    }

    /// The call screen shows the cameras at `shown`. Returns true when `size` changed.
    mutating func show(_ shown: CallShownSize) -> Bool {
        self.shown = shown
        guard shown == .large, size == .small else { return false }
        size = .large
        return true
    }

    /// Before the cameras are planned for the person's new choice.
    mutating func cameraTurned(on isOn: Bool) {
        isCameraOn = isOn
        if !isOn {
            size = .large
        }
    }

    /// The screen shows the camera smaller than it captures, so a wait of `shrinkDelay` should run.
    var waitsToShrink: Bool {
        isCameraOn && shown == .small && size == .large
    }

    /// The wait is over. Returns true when `size` changed.
    mutating func shrink() -> Bool {
        guard waitsToShrink else { return false }
        size = .small
        return true
    }
}
