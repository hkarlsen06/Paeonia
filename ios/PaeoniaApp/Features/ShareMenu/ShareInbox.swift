import Foundation
import UIKit

/// Takes what the share menu handed over into the outbox, oldest first. From then on it is sent like everything
/// else. Before the queue runs for the first time, `clearQueued` finds the parcels whose writes are in it already.
final class ShareInbox {
    static let shared = ShareInbox(makeSender: { .live })

    private let store: ShareMenuStore
    private let makeSender: () -> CameraSender?
    private var madeSender: CameraSender?
    private let defaults: UserDefaults
    private let isOnScreen: () -> Bool
    private var running: Task<Bool, Never>?

    private static let takenKey = "paeonia.shareMenu.taken"
    /// More ids than the writes of one parcel use.
    private static let operationsPerParcel = 400

    /// `makeSender` opens the phone's database, so it waits until there is something to take in. It gives nil while
    /// the database can't be read. A push after a restart reaches this before the phone is unlocked.
    init(
        store: ShareMenuStore = .live, makeSender: @escaping () -> CameraSender?, defaults: UserDefaults = .standard,
        isOnScreen: @escaping () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.store = store
        self.makeSender = makeSender
        self.defaults = defaults
        self.isOnScreen = isOnScreen
    }

    private var sender: CameraSender? {
        if madeSender == nil { madeSender = makeSender() }
        return madeSender
    }

    var hasWaiting: Bool { store.folder?.readyParcels().isEmpty == false }

    /// True when the queue got something. Only for the couple the parcels were shared in. One from an earlier
    /// couple is deleted unread. `hasSettled` when the app has been on the screen for a moment.
    @discardableResult
    func takeIn(
        for account: CameraSender.Account, token: LocalPrivacyWriteGuard.Token? = nil, hasSettled: Bool = false,
        now: Date = .now
    ) async -> Bool {
        // From before the key is read, so a sign-out under way stops it.
        let token = token ?? LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: account.userID)
        let earlier = running
        let task = Task {
            _ = await earlier?.value
            return await takeAll(for: account, token: token, hasSettled: hasSettled, now: now)
        }
        running = task
        return await task.value
    }

    /// The app closed right after it had queued a parcel, and the parcel is still there. This finds it while the queue
    /// still has its writes, so it must be done before the queue runs. It opens nothing, so what the person writes
    /// now doesn't wait for photos and films.
    func clearQueued(for account: CameraSender.Account) async {
        guard let folder = store.folder else { return }
        let ready = folder.readyParcels()
        guard !ready.isEmpty, let sender else { return }
        for parcel in ready where await (try? isQueued(parcel.parcel, of: account, in: sender)) == true {
            setTaken(parcel.parcel)
            remove(parcel, from: folder)
        }
    }

    private func takeAll(
        for account: CameraSender.Account, token: LocalPrivacyWriteGuard.Token, hasSettled: Bool, now: Date
    ) async -> Bool {
        guard let folder = store.folder else { return false }
        let ready = folder.readyParcels()
        // Closed until the phone is unlocked the first time after a restart, or until the couple's keys are open. A
        // later chance takes it.
        guard !ready.isEmpty, let sender, sender.currentAccount() == account,
              let key = try? store.readKey()
        else { return false }
        var hasTaken = false
        for parcel in ready {
            let tries = folder.tries(of: parcel.parcel)
            if !key.belongs(to: account) || key.door != parcel.door || isTaken(parcel.parcel) {
                remove(parcel, from: folder)
            } else if tries.isHeldBack, await (try? isQueued(parcel.parcel, of: account, in: sender)) == true {
                // The app closed after it had queued it. Found before the queue runs and forgets what it has sent.
                setTaken(parcel.parcel)
                remove(parcel, from: folder)
                hasTaken = true
            } else if tries.isHopeless {
                giveUp(parcel, in: folder)
            } else if !tries.isHeldBack || hasSettled,
                      let taken = await attempt(parcel, in: folder, now: now, take: {
                          try await take(parcel, with: key, for: account, token: token, through: sender)
                      }) {
                // Once it is noted as taken, because this takes a moment and the app may close in the middle.
                if let saved = taken.saved { await show(saved, of: account, in: sender.imageCache) }
                hasTaken = true
            }
        }
        return hasTaken
    }

    /// The queue has it.
    private struct Taken {
        /// Nil when the queue had it from before.
        var saved: CameraSender.Saved?
        /// False when a part of it could never be read.
        var isWhole = true
    }

    /// Runs one try at `take`. Nil when the queue didn't get it.
    private func attempt(
        _ parcel: ShareFolder.Ready, in folder: ShareFolder, now: Date, take: () async throws -> Taken
    ) async -> Taken? {
        let attempt = ShareTry(parcel.parcel, in: folder, isOnScreen: isOnScreen())
        defer { attempt.end() }
        do {
            let taken = try await take()
            setTaken(parcel.parcel)
            remove(parcel, from: folder)
            if !taken.isWhole { folder.noteLost() }
            return taken
        } catch is OpenedParcel.Unreadable {
            giveUp(parcel, in: folder)
        } catch CameraSender.Failure.ended {
            // The person signed out or the keys closed. The parcel itself didn't fail.
            attempt.takeBack()
        } catch {
            // Such as a full phone. It stays, and the next chance tries again.
            if attempt.fail(at: now) { giveUp(parcel, in: folder) }
        }
        return nil
    }

    private func remove(_ parcel: ShareFolder.Ready, from folder: ShareFolder) {
        try? folder.remove(parcel)
        folder.forgetTries(of: parcel.parcel)
        ShareWake.cancel(for: parcel.parcel)
    }

    /// The person is told the next time the app is open.
    private func giveUp(_ parcel: ShareFolder.Ready, in folder: ShareFolder) {
        folder.noteLost()
        setTaken(parcel.parcel)
        remove(parcel, from: folder)
    }

    /// The open app shows it as sending, as after a send from the camera. The queue and the memories tell their
    /// screens themselves.
    private func show(
        _ saved: CameraSender.Saved, of account: CameraSender.Account,
        in imageCache: (any MemoryMediaImageCacheWriting)?
    ) async {
        for story in saved.stories {
            await story.cacheOwnCopy(
                in: imageCache, authorID: account.userID, videoGeneration: saved.videoGeneration)
        }
        if !saved.messages.isEmpty { LocalStoreChanges.post(.threadChat, ownerUserID: account.userID) }
    }

    /// Everything that can be read goes into the queue in one save, or nothing does.
    private func take(
        _ ready: ShareFolder.Ready, with key: ShareKey, for account: CameraSender.Account,
        token: LocalPrivacyWriteGuard.Token, through sender: CameraSender
    ) async throws -> Taken {
        if try await isQueued(ready.parcel, of: account, in: sender) { return Taken() }
        let opened = try await OpenedParcel.open(ready, with: key.privateKey)
        defer { opened.deleteFiles() }
        var sender = sender
        sender.operationProvider = ShareMenuOperations(
            parcel: ready.parcel, madeAt: opened.waitedForSubscription ? opened.parcel.sharedAt : nil,
            base: sender.operationProvider)
        return Taken(
            saved: try await sender.send(opened, from: account, token: token), isWhole: opened.isWhole)
    }

    // MARK: - Once

    /// The app closed after it had queued the parcel and before it had deleted it.
    private func isQueued(
        _ parcel: UUID, of account: CameraSender.Account, in sender: CameraSender
    ) async throws -> Bool {
        let ids = Set((0..<Self.operationsPerParcel).map { ShareMenuOperations.id($0, of: parcel) })
        let kinds: [SyncPendingOperationKind] = [
            .createChatThreadWithMessage, .sendThreadMessage, .postStory, .createMemory,
        ]
        for kind in kinds {
            let queued = try await sender.outbox.inFlightOperations(ownerUserID: account.userID, kind: kind)
            if queued.contains(where: { ids.contains($0.operation.id) }) { return true }
        }
        return false
    }

    private func isTaken(_ parcel: UUID) -> Bool {
        defaults.stringArray(forKey: Self.takenKey)?.contains(parcel.uuidString) == true
    }

    private func setTaken(_ parcel: UUID) {
        let taken = (defaults.stringArray(forKey: Self.takenKey) ?? []) + [parcel.uuidString]
        defaults.set(Array(taken.suffix(50)), forKey: Self.takenKey)
    }
}

extension ShareInbox {
    /// What the open app looks for shares again on.
    struct Chance: Equatable {
        let account: CameraSender.Account?
        let isActive: Bool
        /// The tabs open on saved keys, which only read. A share can go into the queue once the server has confirmed
        /// them, however long that takes.
        let hasConfirmedKeys: Bool

        init(account: CameraSender.Account?, isActive: Bool, access: EncryptionAccess = .shared) {
            self.account = account
            self.isActive = isActive
            hasConfirmedKeys = account.map { access.canOpen(user: $0.userID, couple: $0.coupleID) } ?? false
        }
    }
}

extension CameraSender {
    /// Works with no screen, when iOS starts the app for a share. Nil while the phone's database can't be read.
    static var live: CameraSender? {
        guard let container = PaeoniaLocalStore.sharedIfAvailable?.container else { return nil }
        return CameraSender(
            outbox: SwiftDataPendingSyncOperationRepository(container: container),
            memories: SwiftDataMemoryRecordRepository(container: container),
            chats: ThreadChatServiceFactory.makeDefault(), chatCache: FileThreadChatCache.shared,
            imageCache: MemoryMediaImageDiskCache(), operationProvider: SyncClientOperationFactory.shared,
            currentAccount: {
                guard let identity = PendingSyncAccess.currentIdentity, let coupleID = identity.coupleID
                else { return nil }
                return Account(userID: identity.userID, coupleID: coupleID)
            }
        )
    }
}
