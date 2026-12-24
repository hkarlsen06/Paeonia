import CryptoKit
import Foundation
import Synchronization

nonisolated protocol WaitingLetterStoring: Sendable {
    /// Nil when there is none. Throws when it can't be read now, as while the phone is locked.
    func letter(ownerUserID: UUID) throws -> WaitingLetter?
    /// Changes the stored letter in one step, so a write never brings back one a purge removed.
    @discardableResult
    func update(ownerUserID: UUID, _ change: (inout WaitingLetter?) -> Void) throws -> WaitingLetter?
    /// Removes what `scope` takes with it. Throws when it could not, so the purge tries again.
    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) throws
}

/// One file per person, encrypted with the app's own key, locked with the phone and left out of
/// backups. No server knows that it exists.
nonisolated final class WaitingLetterStore: WaitingLetterStoring {
    static let shared = WaitingLetterStore()
    static let folder = "WaitingLetter"

    private let directoryURL: URL
    private let now: @Sendable () -> Date
    private let access = Mutex(())

    init(
        directoryURL: URL = .applicationSupportDirectory.appending(path: WaitingLetterStore.folder),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directoryURL = directoryURL
        self.now = now
    }

    func letter(ownerUserID: UUID) throws -> WaitingLetter? {
        try access.withLock { _ in try read(ownerUserID) }
    }

    @discardableResult
    func update(ownerUserID: UUID, _ change: (inout WaitingLetter?) -> Void) throws -> WaitingLetter? {
        try access.withLock { _ in
            let before = try read(ownerUserID)
            var letter = before
            change(&letter)
            guard letter != before else { return letter }
            if let letter {
                let sealed = try AppPrivatePreferences.seal(JSONEncoder().encode(letter), key: key(ownerUserID))
                try AppStoragePrivacy.write(sealed, to: url(ownerUserID), complete: true)
            } else {
                try remove(ownerUserID)
            }
            return letter
        }
    }

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) throws {
        try access.withLock { _ in
            switch scope {
            case .departingUser:
                try remove(ownerUserID)
            case let .relationshipContentPurged(isAccessCheck):
                guard let letter = try read(ownerUserID), letter.endsWithCouple else { return }
                // Clearing the saved access comes from the access check. When that fails right after
                // a pairing, it goes by what the phone saved before, as if this couple had ended.
                if isAccessCheck, letter.waitsForServer(on: now()) { return }
                try remove(ownerUserID)
            case .relationshipAccessHidden:
                break
            }
        }
    }

    private func read(_ ownerUserID: UUID) throws -> WaitingLetter? {
        let sealed: Data
        do {
            sealed = try Data(contentsOf: url(ownerUserID))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        do {
            let clear = try AppPrivatePreferences.open(sealed, key: key(ownerUserID))
            return try JSONDecoder().decode(WaitingLetter.self, from: clear)
        } catch is CryptoKitError {
            // Damaged, so nobody can read it again.
            return nil
        } catch is DecodingError {
            return nil
        }
    }

    private func remove(_ ownerUserID: UUID) throws {
        do { try FileManager.default.removeItem(at: url(ownerUserID)) } catch CocoaError.fileNoSuchFile {}
    }

    private func key(_ ownerUserID: UUID) -> String {
        "paeonia.waitingLetter.\(ownerUserID.uuidString.lowercased())"
    }

    private func url(_ ownerUserID: UUID) -> URL {
        directoryURL.appending(path: ownerUserID.uuidString.lowercased() + ".letter")
    }
}
