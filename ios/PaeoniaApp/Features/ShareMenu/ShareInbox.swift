import Foundation
import UIKit

/// Takes what the share menu handed over into the outbox, oldest first. From then on it is sent like everything
/// else. Always before the queue runs, so a parcel that is taken in twice still finds the writes from the first time.
final class ShareInbox {
    static let shared = ShareInbox(sender: .live)

    private let store: ShareMenuStore
    private let sender: CameraSender
    private let defaults: UserDefaults
    private let isOnScreen: () -> Bool
    private var running: Task<Bool, Never>?

    private static let takenKey = "paeonia.shareMenu.taken"
    /// More ids than the writes of one parcel use.
    private static let operationsPerParcel = 400

    init(
        store: ShareMenuStore = .live, sender: CameraSender, defaults: UserDefaults = .standard,
        isOnScreen: @escaping () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.store = store
        self.sender = sender
        self.defaults = defaults
        self.isOnScreen = isOnScreen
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

    private func takeAll(
        for account: CameraSender.Account, token: LocalPrivacyWriteGuard.Token, hasSettled: Bool, now: Date
    ) async -> Bool {
        // The couple's keys are open, or a later chance takes it.
        guard let folder = store.folder, sender.currentAccount() == account else { return false }
        let ready = folder.readyParcels()
        // Closed until the phone is unlocked the first time after a restart.
        guard !ready.isEmpty, let key = try? store.readKey() else { return false }
        var hasTaken = false
        for parcel in ready {
            let tries = folder.tries(of: parcel.parcel)
            if !key.belongs(to: account) || key.door != parcel.door || isTaken(parcel.parcel) {
                remove(parcel, from: folder)
            } else if tries.isHeldBack, await (try? isQueued(parcel.parcel, of: account)) == true {
                // The app closed after it had queued it. Found before the queue runs and forgets what it has sent.
                setTaken(parcel.parcel)
                remove(parcel, from: folder)
                hasTaken = true
            } else if tries.isHopeless {
                giveUp(parcel, in: folder)
            } else if !tries.isHeldBack || hasSettled {
                let isQueued = await attempt(parcel, in: folder, now: now) {
                    try await take(parcel, with: key, for: account, token: token)
                }
                hasTaken = hasTaken || isQueued
            }
        }
        return hasTaken
    }

    /// Runs one try at `take`, which says whether everything in the parcel could be read. True when it is queued.
    private func attempt(
        _ parcel: ShareFolder.Ready, in folder: ShareFolder, now: Date, take: () async throws -> Bool
    ) async -> Bool {
        let attempt = ShareTry(parcel.parcel, in: folder, isOnScreen: isOnScreen())
        defer { attempt.end() }
        do {
            if try await !take() { folder.noteLost() }
            setTaken(parcel.parcel)
            remove(parcel, from: folder)
            return true
        } catch is OpenedParcel.Unreadable {
            giveUp(parcel, in: folder)
        } catch CameraSender.Failure.ended {
            // The person signed out or the keys closed. The parcel itself didn't fail.
            attempt.takeBack()
        } catch {
            // Such as a full phone. It stays, and the next chance tries again.
            if attempt.fail(at: now) { giveUp(parcel, in: folder) }
        }
        return false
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
    private func show(_ saved: CameraSender.Saved, of account: CameraSender.Account) async {
        for story in saved.stories {
            await story.cacheOwnCopy(
                in: sender.imageCache, authorID: account.userID, videoGeneration: saved.videoGeneration)
        }
        if !saved.messages.isEmpty { LocalStoreChanges.post(.threadChat, ownerUserID: account.userID) }
    }

    /// False when a part of it could never be read. The rest is queued.
    private func take(
        _ ready: ShareFolder.Ready, with key: ShareKey, for account: CameraSender.Account,
        token: LocalPrivacyWriteGuard.Token
    ) async throws -> Bool {
        if try await isQueued(ready.parcel, of: account) { return true }
        let opened = try await OpenedParcel.open(ready, with: key.privateKey)
        defer { opened.deleteFiles() }
        var sender = sender
        sender.operationProvider = ShareMenuOperations(
            parcel: ready.parcel, madeAt: opened.waitedForSubscription ? opened.parcel.sharedAt : nil,
            base: sender.operationProvider)
        await show(try await sender.send(opened, from: account, token: token), of: account)
        return opened.isWhole
    }

    // MARK: - Once

    /// The app closed after it had queued the parcel and before it had deleted it.
    private func isQueued(_ parcel: UUID, of account: CameraSender.Account) async throws -> Bool {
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

extension CameraSender {
    /// Works with no screen, when iOS starts the app for a share.
    static var live: CameraSender {
        let container = PaeoniaLocalStore.shared.container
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
