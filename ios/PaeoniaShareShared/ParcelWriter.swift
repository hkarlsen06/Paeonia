import CryptoKit
import Foundation

/// Seals a parcel and hands it to the app, or leaves nothing.
nonisolated struct ParcelWriter: Sendable {
    let parcel: SharedParcel
    let door: ShareDoor
    let folder: ShareFolder

    /// `fill` gives the content of the item at a place in the list, as it comes.
    @concurrent
    func handOver(_ fill: @Sendable (Int, ShareSeal.Sealer) async throws -> Void) async throws {
        let key = try P256.KeyAgreement.PublicKey(x963Representation: door.publicKey)
        folder.removeAbandoned(before: .now.addingTimeInterval(-3_600))
        let work = try folder.beginPacking(parcel.id)
        do {
            var context = ShareSeal.Context(door: door.id, parcel: parcel.id, name: ShareFolder.manifest)
            let manifest = work.appending(path: ShareFolder.manifest)
            let sealer = try ShareSeal.Sealer(manifest, for: key, in: context)
            try sealer.append(JSONEncoder().encode(parcel))
            try sealer.finish()
            context.manifest = try Data(contentsOf: manifest)
            for index in parcel.items.indices {
                context.name = "\(index)"
                let sealer = try ShareSeal.Sealer(work.appending(path: context.name), for: key, in: context)
                try await fill(index, sealer)
                try Task.checkCancellation()
                try sealer.finish()
            }
            try folder.handOver(parcel.id, through: door.id)
        } catch {
            folder.stopPacking(parcel.id)
            throw error
        }
    }
}
