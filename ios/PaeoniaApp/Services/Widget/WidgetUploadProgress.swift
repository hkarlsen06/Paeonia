import Foundation

/// How far one drawing's upload got. It is saved with the "not sent yet"
/// marker, so a retry reuses the same revision, reservation, storage object,
/// and operation IDs. The server replays an operation it already applied
/// (`runClientOperation`), so a response lost after the server committed is
/// answered from the stored result instead of creating a second revision.
nonisolated struct WidgetUploadProgress: Codable, Equatable, Sendable {
    /// The parts of `MediaUploadReservation` needed to finalize again.
    struct Reservation: Codable, Equatable, Sendable {
        let mediaAssetID: UUID
        let bucket: String
        let storagePath: String
        let context: MediaUploadContext?

        init(_ reservation: MediaUploadReservation) {
            mediaAssetID = reservation.mediaAssetID
            bucket = reservation.bucket
            storagePath = reservation.storagePath
            context = reservation.context
        }

        var mediaUploadReservation: MediaUploadReservation {
            MediaUploadReservation(
                mediaAssetID: mediaAssetID,
                bucket: bucket,
                storagePath: storagePath,
                uploadURL: nil,
                context: context
            )
        }
    }

    let revisionID: UUID
    /// Nil on an older, unencrypted reservation. Never resume that upload or move a
    /// private reservation into the shared canvas after pairing.
    let personal: Bool?
    let reserveOperation: SyncClientOperation
    let finalizeOperation: SyncClientOperation
    var reservation: Reservation?
    var storageID: String?
    var isFinalized = false
    /// The exact submit request, including its parent and validation time, so a
    /// replay matches the stored request.
    var submission: WidgetDrawingRevisionSubmission?
    var submitOperation: SyncClientOperation?
    /// Nil on older sends. A recorded expectation with a nil revision requires an empty draft.
    var firstDayCondition: FirstDayDrawingPrecondition?

    init(
        revisionID: UUID, reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation, personal: Bool = false
    ) {
        self.revisionID = revisionID
        self.personal = personal
        self.reserveOperation = reserveOperation
        self.finalizeOperation = finalizeOperation
    }
}
