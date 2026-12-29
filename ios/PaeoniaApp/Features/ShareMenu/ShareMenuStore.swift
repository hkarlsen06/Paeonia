import CryptoKit
import Foundation

/// The share menu's door and everything that waits behind it on this phone.
nonisolated struct ShareMenuStore: Sendable {
    let folder: ShareFolder?
    var key = ShareKey.item
    var door = ShareKeychainItem.door
    var stopWaking: @Sendable (UUID) -> Void = { ShareWake.cancel(for: $0) }

    static let live = ShareMenuStore(folder: .shared)

    /// Lets the person share to the couple they are in, with these questions in the list. A door of somebody else
    /// or of an earlier couple goes first, with everything that waits behind it.
    func open(for account: CameraSender.Account, questions: [ShareDoor.Question], startsApp: Bool) throws {
        guard let folder else { return }
        var key = try readKey()
        if key?.belongs(to: account) != true {
            try removeAll()
            let new = ShareKey(userID: account.userID, coupleID: account.coupleID)
            try self.key.write(JSONEncoder().encode(new))
            key = new
        }
        guard let key else { return }
        let door = ShareDoor(
            id: key.door, publicKey: try key.privateKey.publicKey.x963Representation, questions: questions,
            startsApp: startsApp)
        try self.door.write(JSONEncoder().encode(door))
        if folder.openDoor != key.door { try folder.open(key.door) }
    }

    /// Not after a sign-out or a breakup since `token`. Nothing depends on a failure, because the door just stays
    /// as it was, and the next change tries again.
    @concurrent
    func open(
        for account: CameraSender.Account, questions: [CameraQuestion], startsApp: Bool,
        token: LocalPrivacyWriteGuard.Token
    ) async {
        let questions = questions.map { ShareDoor.Question(id: $0.id, title: $0.title, date: $0.date) }
        try? LocalPrivacyWriteGuard.shared.write(ownerUserID: account.userID, token: token) {
            try open(for: account, questions: questions, startsApp: startsApp)
        }
    }

    func readKey() throws -> ShareKey? {
        try key.read().map { try JSONDecoder().decode(ShareKey.self, from: $0) }
    }

    /// A lapsed subscription only closes the door, and what waits is sent when it is back. After a sign-out or a
    /// breakup nothing is left, and nothing can be opened.
    func purge(for scope: LocalPrivacyPurgeScope) throws {
        if scope == .relationshipAccessHidden { try close() } else { try removeAll() }
    }

    func close() throws {
        try all([{ try folder?.close() }, { try door.remove() }, { try folder?.markLapse() }])
    }

    /// The key goes first. Without it, whatever is left can't be read.
    func removeAll() throws {
        // The folder is what tells which ones wait.
        let waiting = folder?.readyParcels().map(\.parcel) ?? []
        defer { waiting.forEach(stopWaking) }
        try all([{ try key.remove() }, { try door.remove() }, { try folder?.removeAll() }])
    }

    /// One that fails doesn't stop the others.
    private func all(_ steps: [() throws -> Void]) throws {
        var failure: (any Error)?
        for step in steps {
            do { try step() } catch { failure = failure ?? error }
        }
        if let failure { throw failure }
    }
}
