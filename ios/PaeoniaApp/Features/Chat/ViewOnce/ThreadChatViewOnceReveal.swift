import Observation

/// How an open of a view-once message ended.
enum ThreadChatViewOnceOpening {
    /// Opened for good, and the picture shows.
    case shown
    /// Nobody could see the picture when the open was saved, so the message is unopened again.
    case takenBack
    /// Nobody could see the picture, but its open was already on its way to the server.
    case sentUnseen
    /// The open could not be saved.
    case failed
}

/// One look at a view-once photo or video, from the tap until the viewer closes.
///
/// The server deletes the media once a message is opened, so an open must mean that the person saw the
/// picture. The picture loads first and waits. The message opens only when the person can see the viewer,
/// and `show` checks that once more as the picture comes up. An open that was saved behind the App Lock or a
/// closed viewer is taken back.
@Observable
final class ThreadChatViewOnceReveal {
    /// How well the person can see the viewer.
    enum Sight {
        /// Behind the App Lock or the call's screen, or in the background.
        case covered
        /// On the screen, but iOS has something over it, such as Control Center or the app switcher.
        case behindSystem
        case clear
    }

    enum Stage: Equatable {
        case loading
        /// The picture is ready and waits until the person can see it.
        case waiting
        case opening
        /// Opened for good while nobody could see it. The picture shows as soon as somebody can.
        case openedUnseen
        case showing
        case failed(PaeoniaFailure)
    }

    private(set) var stage = Stage.loading
    private(set) var sight = Sight.covered
    @ObservationIgnored private var isCaptured = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var hasNotedScreenshot = false

    /// Opens the message for good. It calls `show` once that is saved on this phone.
    @ObservationIgnored private let open: (_ show: () -> Bool) async -> ThreadChatViewOnceOpening
    @ObservationIgnored private let onScreenshot: () -> Void
    /// The message opened for good after the viewer closed.
    @ObservationIgnored private let onOpenedAfterClosing: () -> Void
    /// The viewer is on its way off the screen without `close`, such as when a call starts.
    @ObservationIgnored private let isLeaving: () -> Bool

    init(
        open: @escaping (_ show: () -> Bool) async -> ThreadChatViewOnceOpening,
        onScreenshot: @escaping () -> Void,
        onOpenedAfterClosing: @escaping () -> Void = {},
        isLeaving: @escaping () -> Bool = { false }
    ) {
        self.open = open
        self.onScreenshot = onScreenshot
        self.onOpenedAfterClosing = onOpenedAfterClosing
        self.isLeaving = isLeaving
    }

    var isShowing: Bool { stage == .showing }

    /// A video plays, with its sound, only while it can be seen.
    var isPlaying: Bool { isShowing && sight != .covered }

    /// The message can't be opened again, so this phone's copy goes when the viewer closes.
    var isOpened: Bool { isShowing || stage == .openedUnseen }

    var failure: PaeoniaFailure? {
        if case let .failed(failure) = stage { failure } else { nil }
    }

    // MARK: - What happens to the viewer

    func loaded() {
        guard stage == .loading else { return }
        stage = .waiting
        openIfSeen()
    }

    func failed(_ failure: PaeoniaFailure) {
        stage = .failed(failure)
    }

    func retry() {
        stage = .loading
    }

    /// The person can see the viewer better or worse than before, or a screen recording started or ended.
    func update(_ sight: Sight, isCaptured: Bool) {
        self.sight = sight
        self.isCaptured = isCaptured
        openIfSeen()
        noteRecording()
    }

    /// The viewer closes, from the tap on, so nothing opens while it slides away.
    func close() {
        isClosed = true
    }

    /// Once per viewing, and only while the picture can be seen.
    func noteScreenshot() {
        guard isPlaying, !hasNotedScreenshot else { return }
        hasNotedScreenshot = true
        onScreenshot()
    }

    // MARK: - Opening

    private var canOpen: Bool {
        sight == .clear && !isClosed && !isLeaving()
    }

    private func openIfSeen() {
        guard canOpen else { return }
        if stage == .openedUnseen { _ = show() }
        guard stage == .waiting else { return }
        stage = .opening
        Task {
            switch await open(show) {
            case .shown: break
            case .takenBack: stage = .waiting
            case .sentUnseen:
                stage = .openedUnseen
                // The viewer closed before the open counted, so its own cleanup kept the phone's copy.
                if isClosed { onOpenedAfterClosing() }
            case .failed: stage = .failed(.other)
            }
            // The cover can be gone again by now.
            openIfSeen()
        }
    }

    /// Returns whether the picture came up in front of the person.
    private func show() -> Bool {
        guard canOpen else { return false }
        stage = .showing
        noteRecording()
        return true
    }

    /// A recording that was already running when the picture came up, or when the phone was unlocked.
    private func noteRecording() {
        if isCaptured { noteScreenshot() }
    }
}
