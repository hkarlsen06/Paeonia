#if os(Linux)
import Foundation

// Linux has no ImageIO or PencilKit. Require the exact descriptors and bytes of both fixtures.
package nonisolated struct EncryptedMediaMetadata: Codable, Equatable, Sendable {
    let mimeType: String
    let fileExtension: String
    var width: Int?
    var height: Int?
    var durationMs: Int?

    private func sample(for item: MediaFileIdentity) throws -> ReviewFile {
        switch (item.purpose, item.mediaType) {
        case ("memory_photo", "image") where self == Self(
            mimeType: "image/jpeg", fileExtension: "jpg", width: 1_143, height: 1_600
        ):
            return .beach
        case ("widget_drawing_payload", "drawing_payload") where self == Self(
            mimeType: "application/octet-stream", fileExtension: "pkdrawing"
        ):
            return .plane
        default:
            throw ContentProtectionError.malformed
        }
    }

    func validate(for item: MediaFileIdentity, length: Int) throws {
        guard try sample(for: item).length == length else { throw ContentProtectionError.malformed }
    }

    func validateContents(_ bytes: Data, for item: MediaFileIdentity) throws {
        try sample(for: item).validate(bytes)
    }
}

nonisolated enum EncryptedMediaPlayback {
    static func validateDrawing(_ data: Data) throws {
        try ReviewFile.plane.validate(data)
    }

    static func validateVoice(_: Data, durationMs _: Int?) throws {
        throw ContentProtectionError.malformed
    }

    // Match the asynchronous validator used by EncryptedMediaDownload on iOS.
    // swiftlint:disable:next async_without_await
    static func validateVideo(at _: URL, metadata _: EncryptedMediaMetadata, for _: MediaFileIdentity) async throws {
        throw ContentProtectionError.malformed
    }
}
#endif
