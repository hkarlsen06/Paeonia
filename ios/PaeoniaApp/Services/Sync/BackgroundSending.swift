import os
import UIKit

/// Sends what waits when iOS starts or wakes Paeonia without a screen, such as when a film has arrived
/// (`UploadTransfers`). Nobody opened the app, so this only opens the account and its keys and runs the send queue.
/// It starts no feed, presence, count of opens, location or prompt. Those belong to the root's screens.
@MainActor
final class BackgroundSending {
    static let shared = BackgroundSending()

    /// Whose queue runs. Both come from this phone's saved session and the server has confirmed the keys for them.
    nonisolated struct Account: Equatable, Sendable {
        let userID: UUID
        let coupleID: UUID
    }

    /// iOS gives a woken app about half a minute.
    private static let keysLimit: Duration = .seconds(15)
    /// What is left for iOS to pause the app in peace.
    private static let reserve: TimeInterval = 3
    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Sync")

    private weak var root: RootViewModel?
    private var running: Task<Void, Never>?

    func connect(to root: RootViewModel) {
        self.root = root
    }

    /// Returns when nothing more can go now. Several at once share one run after the other, so everything that was
    /// there when this was called has had its turn.
    func wake(for reason: StaticString) async {
        let earlier = running
        let run = Task {
            await earlier?.value
            await send(because: reason)
        }
        running = run
        await run.value
    }

    /// Takes in what other processes left for the queue. Runs before the queue, here and when the app opens.
    func takeIn(_ account: Account) async {
        await ShareInbox.shared.takeIn(for: CameraSender.Account(userID: account.userID, coupleID: account.coupleID))
    }

    /// iOS woke Paeonia for something else, which is one more chance for what the share menu left.
    func wakeIfSharesWait(for reason: StaticString) async {
        if ShareInbox.shared.hasWaiting { await wake(for: reason) }
    }

    private func send(because reason: StaticString) async {
        let task = BackgroundTaskToken(name: "Send while closed")
        defer { task.end() }
        let started = ContinuousClock.now
        // Before the first unlock after a restart nothing can be read. The next open sends it.
        guard PaeoniaLocalStore.isReadable, let root, let account = await openAccount(of: root) else {
            Self.logger.notice("Woken for \(reason, privacy: .public): no open account")
            return
        }
        let opened = started.duration(to: .now)
        await takeIn(account)
        if let sync = root.syncService as? PaeoniaSyncService {
            let time = min(25, UIApplication.shared.backgroundTimeRemaining - Self.reserve)
            await sync.sendWhileClosed(
                as: SyncSession(userID: account.userID, activeCoupleID: account.coupleID), within: .seconds(time)
            )
        }
        Self.logger.notice("""
            Woken for \(reason, privacy: .public): account open after \
            \(Int(opened / .milliseconds(1)), privacy: .public) ms, done after \
            \(Int(started.duration(to: .now) / .milliseconds(1)), privacy: .public) ms
            """)
    }

    /// The same rules as for Siri: a signed-in, paired and subscribed account whose content this phone holds. Then the
    /// server checks the keys, as when the app opens.
    private func openAccount(of root: RootViewModel) async -> Account? {
        guard let couple = await root.siriAccess().couple else { return nil }
        let access = EncryptionAccess.shared
        if !access.canOpen(user: couple.ownerUserID, couple: couple.coupleID) {
            await root.openKeys(for: couple.ownerUserID)
        }
        // The root's own screens may be checking them already.
        let deadline = ContinuousClock.now + Self.keysLimit
        while !access.canOpen(user: couple.ownerUserID, couple: couple.coupleID) {
            guard access.isWorking, ContinuousClock.now < deadline,
                  (try? await Task.sleep(for: .milliseconds(100))) != nil else { return nil }
        }
        guard await root.siriAccess().couple == couple else { return nil }
        return Account(userID: couple.ownerUserID, coupleID: couple.coupleID)
    }
}
