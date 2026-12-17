#if os(Linux)
import Foundation

// Linux has no ImageIO, AVFoundation or PencilKit. Keep the descriptor rules and check
// JPEG headers by hand, which covers the synthetic photos this client sends.
nonisolated struct EncryptedMediaMetadata: Codable, Equatable, Sendable {
    let mimeType: String
    let fileExtension: String
    var width: Int?
    var height: Int?
    var durationMs: Int?

    func validate(for item: MediaFileIdentity, length: Int) throws {
        guard length > 0, length <= (try item.byteLimit()) else { throw ContentProtectionError.malformed }
        switch item.mediaType {
        case "image":
            guard mimeType == "image/jpeg", fileExtension == "jpg", durationMs == nil, let width, let height,
                  (1...8_192).contains(width), (1...8_192).contains(height) else { throw ContentProtectionError.malformed }
        case "drawing_payload":
            guard width == nil, height == nil, durationMs == nil, mimeType == "application/octet-stream",
                  fileExtension == "pkdrawing" else { throw ContentProtectionError.malformed }
        default:
            throw ContentProtectionError.malformed
        }
    }

    func validateContents(_ bytes: Data, for item: MediaFileIdentity) throws {
        switch item.mediaType {
        case "image":
            guard let size = JPEG.size(bytes), size.width == width, size.height == height else {
                throw ContentProtectionError.malformed
            }
        case "drawing_payload":
            guard !bytes.isEmpty else { throw ContentProtectionError.malformed }
        default:
            throw ContentProtectionError.malformed
        }
    }
}

nonisolated enum EncryptedMediaPlayback {
    static func validateDrawing(_ data: Data) throws {
        guard !data.isEmpty else { throw ContentProtectionError.malformed }
    }

    static func validateVoice(_: Data, durationMs _: Int?) throws {
        throw ContentProtectionError.malformed
    }

    // swiftlint:disable:next async_without_await
    static func validateVideo(at _: URL, metadata _: EncryptedMediaMetadata, for _: MediaFileIdentity) async throws {
        throw ContentProtectionError.malformed
    }
}

nonisolated enum JPEG {
    /// Width and height from the first start-of-frame marker.
    static func size(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var index = 2
        while index + 9 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            if (0xC0...0xC3).contains(marker) {
                let height = Int(bytes[index + 5]) << 8 | Int(bytes[index + 6])
                let width = Int(bytes[index + 7]) << 8 | Int(bytes[index + 8])
                return (width, height)
            }
            index += 2 + length
        }
        return nil
    }
}
#endif
