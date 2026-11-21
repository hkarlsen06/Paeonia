import Foundation

/// An outcome of a memory action, shown through the shared banner. Copy says what
/// happened in plain words; the underlying error is logged in debug builds only.
enum MemoriesNotice: Equatable {
    case createFailed
    case editFailed
    case loadFailed
    case draftSaveFailed
    case photoUploadFailed
    case deleteFailed
    case noteFailed
    /// The partner deleted the memory while this person was changing it.
    case memoryRemoved
    /// The title or note is longer than the server accepts.
    case textTooLong
    /// The person deleted their memory after it joined another memory, so only their part came
    /// off: their photos and note from a visit, their photos from a call.
    case ownPartRemovedAfterJoin(MemoryJoinKind)
    /// A place picked for a memory that joined another memory meanwhile, which keeps its own place.
    case placeNotAddedAfterJoin(MemoryJoinKind)
    case photoSaved
    /// A Live Photo saved without its movement, because its clip could not load or Photos took no pair.
    case photoSavedStill
    case photoSaveDenied
    case photoSaveFailed
    case videoSaveFailed

    var banner: PaeoniaBannerContent {
        switch self {
        case .photoSaved:
            .info(message: String(localized: .memoriesNoticePhotoSavedMessage), systemImage: "square.and.arrow.down")
        case .photoSavedStill:
            .info(
                message: String(localized: .memoriesNoticePhotoSavedStillMessage), systemImage: "square.and.arrow.down"
            )
        case .ownPartRemovedAfterJoin, .placeNotAddedAfterJoin:
            .info(message: String(localized: message), systemImage: "info.circle")
        default:
            .error(title: String(localized: title), message: String(localized: message), timing: timing)
        }
    }

    /// Photo access is fixed in Settings, and a removed memory means the changes are gone.
    private var timing: PaeoniaBannerTiming {
        self == .photoSaveDenied || self == .memoryRemoved ? .untilDismissed : .standard
    }

    private var title: LocalizedStringResource {
        switch self {
        case .createFailed:
            .memoriesNoticeCreateFailedTitle
        case .editFailed:
            .memoriesNoticeEditFailedTitle
        case .loadFailed, .draftSaveFailed:
            .commonLoadFailedTitle
        case .photoUploadFailed:
            .memoriesNoticePhotoFailedTitle
        case .deleteFailed:
            .memoriesNoticeDeleteFailedTitle
        case .noteFailed:
            .memoriesNoticeNoteFailedTitle
        case .memoryRemoved:
            .memoriesEditorRemovedTitle
        case .textTooLong:
            .memoriesNoticeTooLongTitle
        case .photoSaveDenied:
            .memoriesNoticePhotoSaveDeniedTitle
        case .photoSaveFailed, .photoSaved, .photoSavedStill, .ownPartRemovedAfterJoin, .placeNotAddedAfterJoin:
            .memoriesNoticePhotoSaveFailedTitle
        case .videoSaveFailed:
            .memoriesNoticeVideoSaveFailedTitle
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .draftSaveFailed:
            .memoriesDraftSaveFailed
        case .photoUploadFailed:
            .memoriesNoticePhotoFailedMessage
        case .memoryRemoved:
            .memoriesNoticeMemoryRemovedMessage
        case .textTooLong:
            .memoriesNoticeTooLongMessage
        case .photoSaveDenied:
            .memoriesNoticePhotoSaveDeniedMessage
        case .ownPartRemovedAfterJoin(.visit):
            .memoriesNoticeOwnPartRemovedMessage
        case .ownPartRemovedAfterJoin(.call):
            .memoriesNoticeOwnPhotosRemovedAfterCallMessage
        case .placeNotAddedAfterJoin(.visit):
            .memoriesNoticePlaceNotAddedMessage
        case .placeNotAddedAfterJoin(.call):
            .memoriesNoticePlaceNotAddedAfterCallMessage
        case .createFailed, .editFailed, .loadFailed, .deleteFailed, .noteFailed, .photoSaveFailed, .videoSaveFailed,
             .photoSaved, .photoSavedStill:
            .memoriesNoticeRetryMessage
        }
    }
}
