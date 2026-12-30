import Foundation

/// The files of a queued write are on their way with iOS. The write waits without holding up the queue, and goes on
/// when they have arrived.
nonisolated struct UploadUnderway: Error {}

/// What became of the last try to send a file.
nonisolated enum UploadStanding {
    case none
    case underway
    /// The reservation is nil after a relaunch.
    case stored(id: String, reservation: MediaUploadReservation?)
    /// The server has taken the file in, so nothing is left to do for it.
    case finalized
    case failed(any Error)
}

/// Sends the files of one queued write while the app is paused or closed (`UploadTransfers`). The review partner
/// compiles this file and `MediaUploader` for Linux, which has no such thing, so they know only this.
nonisolated protocol UploadErrand: Sendable {
    /// A failure is told once, and the next try starts over.
    func standing(of file: EncryptedMediaUploadStore.Prepared) -> UploadStanding
    /// False when the file arrived in the meantime, and nothing starts.
    func begin(_ file: EncryptedMediaUploadStore.Prepared, reservation: MediaUploadReservation) throws -> Bool
    func finalized(_ file: EncryptedMediaUploadStore.Prepared)
    /// The server doesn't have the file after all.
    func forget(_ file: EncryptedMediaUploadStore.Prepared)
    /// Whether the last try to send this file got it there.
    func hasArrived(_ asset: UUID) -> Bool
    /// Whether another file of the write may start. A memory can have hundreds, and they go a few at a time. After a
    /// cut, films that shared a slow connection go one by one. `starting` files may not be on their way yet.
    func hasRoom(afterCut: Bool, besides starting: Int) -> Bool
}

nonisolated enum UploadErrands {
    /// The write that `MediaUploader` uploads for. Without one it uploads while its caller waits.
    @TaskLocal static var current: (any UploadErrand)?
}
