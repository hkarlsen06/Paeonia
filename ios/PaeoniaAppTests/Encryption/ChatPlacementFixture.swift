import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// Mirror the server projection independently of the app's opening code.
nonisolated enum ChatPlacementFixture {
    static func hash(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).paeoniaHexString
    }

    static func projection(
        _ proof: String, route: String, wire: String = "", links: String = "||0"
    ) -> [String: String] {
        ["proof": proof, "route": route, "original": wire.isEmpty ? "-" : hash(wire), "links": hash(links)]
    }

    static func object(route: String, id: String, wire: String, links: String = "||0") -> String {
        hash([route, id, hash(links), wire.isEmpty ? "-" : hash(wire)].joined(separator: "|"))
    }

    static func mediaProof(
        from phone: PaeoniaEncryption, thread: UUID, parent: UUID, asset: UUID, once: Bool
    ) throws -> [String: String] {
        var args: [String: Any] = [
            "p_thread_id": thread.encryptionID, "p_body": "", "p_media_asset_ids": [asset.encryptionID],
            "p_view_once": once, "p_client_operation_id": UUID().encryptionID,
            "p_attachment_message_id": parent.encryptionID
        ]
        try ChatProtection.protect(path: "threads:send_thread_message", arguments: &args, encryption: phone)
        return projection(
            try #require(args["p_message_auth"] as? String), route: "thread:" + thread.encryptionID,
            links: "|" + asset.encryptionID + (once ? "|1" : "|0")
        )
    }
}
