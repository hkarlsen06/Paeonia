import Foundation

nonisolated enum PendingSyncOperationSendResult: Equatable, Sendable {
    case succeeded
    case retry(after: Date?)
    /// The feature shows the write as not sent, and the person decides what happens to it.
    case refused(String)
    /// The write is over, and nobody needs to hear about it.
    case terminalFailure(String)
}

nonisolated protocol PendingSyncOperationHandling: Sendable {
    nonisolated var operationKind: SyncPendingOperationKind { get }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult

    /// True when `gaveUp` puts the content back or shows it as not sent. Only then may
    /// the drain stop retrying an old write. A handler without that keeps retrying,
    /// because ending its write would drop the person's content without a word.
    nonisolated var showsGivenUpWrites: Bool { get }

    /// The drain stopped retrying `operation`, and marks it failed after this
    /// returns. Show the person that it did not send, in the place where the
    /// feature shows a refused write. Does nothing by default.
    func gaveUp(on operation: PendingSyncOperationSnapshot, context: SyncContext) async

    /// True when a visible draft or a live confirmation replaces the queued
    /// copy. An uncertain delivery must not overwrite another draft.
    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool

    /// The same for a write that gives up because its files don't get through. The server has nothing of it, since
    /// `send` hands in the write itself only when all of them are there. Does the same by default.
    func recoverUnsent(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool

    /// The drain saved that `operation` succeeded, so it is never sent again. Delete
    /// files that only a replay needed. Until now, a crash replays the send, which
    /// still needs them. Does nothing by default.
    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async

    /// How long one try of `operation` may run, such as longer for a send that uploads a
    /// big file (`UploadTimeLimit`). Nil, the default, uses the drain's limit.
    nonisolated func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration?

    /// The person took `operation` back after it was tried. A try that is running when
    /// this turns true stops, and the write waits for its next try, which `send` makes
    /// without starting anything new. False by default.
    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool

    /// The asset IDs of the files that `operation` still has to send. iOS stops sending its other ones, and the
    /// write goes on when none of these is on its way. Nil, the default, when it needs all of them.
    func neededFiles(of operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Set<UUID>?

    /// True when all that `send` can still do is delete what an earlier try may have left on the server. That needs
    /// no receipt, however old the write is. Throws when the phone can't tell right now. False by default.
    func onlyDeletes(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool

    /// True while `operation` must stay queued behind an earlier write that hasn't gone through. It
    /// goes in the same run as that write. False by default.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool

    /// True when iOS may send this kind's files on its own (`UploadTransfers`). `send` then throws `UploadUnderway`
    /// once iOS has all of them, and runs again when they have arrived. False by default, and then the queue waits
    /// for each file.
    nonisolated var sendsFilesInBackground: Bool { get }

    /// True when `operation` has files that can start while it still waits behind an earlier write, so iOS has them
    /// before the app closes. `send` must then throw `UploadUnderway` until its turn has come. False by default.
    nonisolated func startsFilesEarly(_ operation: PendingSyncOperationSnapshot) -> Bool

    /// Takes what this kind still needs from writes that are over. Runs before the drain deletes those, and an
    /// error keeps them until the next run. Does nothing by default.
    func rescueFinishedWrites(context: SyncContext) async throws
}

nonisolated extension PendingSyncOperationHandling {
    func reconcile(
        _: OperationAcknowledgment, for _: PendingSyncOperationSnapshot, context _: SyncContext
    ) throws -> PendingSyncOperationSendResult { .succeeded }

    nonisolated var showsGivenUpWrites: Bool { false }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        guard showsGivenUpWrites else { return false }
        await gaveUp(on: operation, context: context)
        return true
    }

    func recoverUnsent(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await recoverUnconfirmed(operation, context: context)
    }

    nonisolated func timeLimit(for _: PendingSyncOperationSnapshot) -> Duration? { nil }

    // swiftlint:disable:next async_without_await
    func isTakenBack(_: PendingSyncOperationSnapshot, context _: SyncContext) async -> Bool { false }

    // swiftlint:disable:next async_without_await discouraged_optional_collection
    func neededFiles(of _: PendingSyncOperationSnapshot, context _: SyncContext) async -> Set<UUID>? { nil }

    func onlyDeletes(_: PendingSyncOperationSnapshot, context _: SyncContext) throws -> Bool { false }

    func waitsForEarlierWrite(_: PendingSyncOperationSnapshot, context _: SyncContext) throws -> Bool { false }

    nonisolated var sendsFilesInBackground: Bool { false }

    nonisolated func startsFilesEarly(_: PendingSyncOperationSnapshot) -> Bool { false }

    // swiftlint:disable:next async_without_await
    func gaveUp(on _: PendingSyncOperationSnapshot, context _: SyncContext) async {}

    // swiftlint:disable:next async_without_await
    func didRecordSuccess(of _: PendingSyncOperationSnapshot) async {}

    func rescueFinishedWrites(context _: SyncContext) throws {}
}
