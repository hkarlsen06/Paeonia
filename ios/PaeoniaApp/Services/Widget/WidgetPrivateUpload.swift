import CryptoKit
import Foundation

/// Only this marker is shared with WidgetKit. Signed upload URLs, media context
/// and accessibility text stay in a sealed, app-private record.
nonisolated struct WidgetPrivateUpload: Codable {
    let recordID: UUID
    let isFirstDay: Bool

    init(_ snapshot: WidgetPendingUploadSnapshot) {
        // Signing in moves one publication between the welcome and signed-in stores.
        // Each copy must keep its own key until its own marker is cleared.
        recordID = UUID()
        isFirstDay = snapshot.isFirstDay
    }

    private func storageKey(in scope: String) -> String {
        "paeonia.widget.privateUpload.1.\(scope).\(recordID.uuidString)"
    }

    private func context(in scope: String) -> Data {
        Data("\(storageKey(in: scope)).\(isFirstDay)".utf8)
    }

    func save(_ snapshot: WidgetPendingUploadSnapshot, in scope: String) throws {
        let key = try WidgetProjectionKeychain.pendingUpload(id: recordID, scope: scope).forWriting()
        let bytes = try JSONEncoder().encode(snapshot)
        guard let sealed = try AES.GCM.seal(bytes, using: key, authenticating: context(in: scope)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        UserDefaults.standard.set(sealed, forKey: storageKey(in: scope))
    }

    func read(in scope: String) throws -> WidgetPendingUploadSnapshot {
        guard let bytes = UserDefaults.standard.data(forKey: storageKey(in: scope)) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let key = try WidgetProjectionKeychain.pendingUpload(id: recordID, scope: scope).read()
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: context(in: scope))
        let snapshot = try JSONDecoder().decode(WidgetPendingUploadSnapshot.self, from: clear)
        guard snapshot.isFirstDay == isFirstDay else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }

    func remove(in scope: String) {
        UserDefaults.standard.removeObject(forKey: storageKey(in: scope))
        try? WidgetProjectionKeychain.pendingUpload(id: recordID, scope: scope).remove()
    }
}
