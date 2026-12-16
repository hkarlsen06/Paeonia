import Foundation

/// A problem to tell the person about, shown through the shared banner.
/// The copy says what happened and what to do next. Errors are logged in debug
/// builds only.
nonisolated enum GamesNotice: Equatable, Sendable {
    case couldNotSaveSettings(PaeoniaFailure)
    case couldNotStartGame(PaeoniaFailure)
    case piccanteSniffFailed(PaeoniaFailure)
    /// The picked word was no longer on offer, so new choices are shown.
    case wordRejected
    /// The same, and the drawing made for that word waits on the canvas of the next round.
    case wordRejectedDrawingKept
    /// A drawing could not be sent and is back on the canvas.
    case drawingRejected
    case drawingUnavailable
    /// The drawing is bigger than the server accepts.
    case drawingTooBig
    /// A guess or give up was refused for good. The round is still open.
    case moveRejected
    /// Queueing a move on the phone failed.
    case couldNotSaveMove
    case couldNotSendInvite(PaeoniaFailure)
    /// "Not now" on a game card did not reach the server, so the card is back.
    case couldNotHideGame(PaeoniaFailure)
    /// An Exquisite corpse part could not be sent and is back on the canvas.
    case exquisiteCorpsePartRejected

    init(_ stored: GameStoredNotice) {
        switch stored {
        case .wordRejected: self = .wordRejected
        case .wordRejectedDrawingKept: self = .wordRejectedDrawingKept
        case .drawingRejected: self = .drawingRejected
        case .moveRejected: self = .moveRejected
        }
    }

    @MainActor
    var banner: PaeoniaBannerContent {
        let timing: PaeoniaBannerTiming = switch self {
        case let .couldNotSaveSettings(failure), let .couldNotStartGame(failure), let .couldNotSendInvite(failure),
             let .couldNotHideGame(failure), let .piccanteSniffFailed(failure):
            .forFailure(failure)
        default: .standard
        }
        return .error(title: title.map { String(localized: $0) }, message: String(localized: message), timing: timing)
    }

    /// The banner's bold line. A notice whose message says it all has none.
    private var title: LocalizedStringResource? {
        switch self {
        case .couldNotSaveSettings: .gamesNoticeSettingsFailedTitle
        case .couldNotStartGame: .gamesNoticeStartFailedTitle
        case .piccanteSniffFailed: .piccanteSniffFailedTitle
        case .wordRejected, .wordRejectedDrawingKept: .gamesNoticeWordRejectedTitle
        case .drawingRejected: .gamesNoticeDrawingRejectedTitle
        case .drawingUnavailable: .gamesNoticeDrawingUnavailableTitle
        case .drawingTooBig: .gamesNoticeDrawingTooBigTitle
        case .moveRejected: .gamesNoticeMoveRejectedTitle
        case .couldNotSaveMove: .gamesNoticeMoveFailedTitle
        case .couldNotSendInvite: .gamesNoticeInviteFailedTitle
        case .couldNotHideGame: .gamesNoticeHideFailedTitle
        case .exquisiteCorpsePartRejected: nil
        }
    }

    /// A call that failed tells the person to check their connection only when the
    /// phone is offline.
    private var message: LocalizedStringResource {
        switch self {
        case .couldNotSaveSettings(.offline), .couldNotStartGame(.offline), .couldNotSendInvite(.offline),
             .couldNotHideGame(.offline):
            .commonOfflineMessage
        case .piccanteSniffFailed(.offline): .piccanteSniffFailedOffline
        case .couldNotSaveSettings(.other), .couldNotStartGame(.other), .couldNotSendInvite(.other),
             .couldNotHideGame(.other), .piccanteSniffFailed(.other):
            .commonActionFailedMessage
        case .wordRejected: .gamesNoticeWordRejectedMessage
        case .wordRejectedDrawingKept: .gamesNoticeWordRejectedKeptDrawingMessage
        case .drawingRejected: .gamesNoticeDrawingRejectedMessage
        case .drawingUnavailable: .gamesNoticeDrawingUnavailableMessage
        case .drawingTooBig: .gamesNoticeDrawingTooBigMessage
        case .moveRejected: .gamesNoticeMoveRejectedMessage
        case .couldNotSaveMove: .gamesNoticeMoveFailedMessage
        case .exquisiteCorpsePartRejected: .exquisiteCorpseNoticePartRejected
        }
    }
}
