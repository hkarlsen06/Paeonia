import Foundation
import UIKit

/// Who sent an invitation: the inviter's name and a small copy of their photo. The
/// inviter's phone seals it with the private link (`PrivatePairingInvitation.sealPreview`),
/// so the person who opens the link sees who they would join, and the server sees neither.
nonisolated struct PairingInviteCard: Codable, Equatable, Sendable {
    let name: String?
    /// A small JPEG, enough for the join screen's avatar.
    let photo: Data?

    static let nameLimit = 64
    static let nameBytes = 256
    static let photoLimit = 30_000
    /// Every card is padded to this size, so the sealed length says nothing about the
    /// name or whether there is a photo. Room for the largest photo and an escaped name.
    static let paddedBytes = 42_000

    enum CodingKeys: String, CodingKey {
        case name = "n"
        case photo = "p"
    }

    init(name: String?, photo: Data?) {
        self.name = name?.trimmedNonEmpty.map { Self.limited(String($0.prefix(Self.nameLimit))) }
            .flatMap(\.trimmedNonEmpty)
        self.photo = photo.flatMap { $0.count <= Self.photoLimit ? $0 : nil }
    }

    var isEmpty: Bool { name == nil && photo == nil }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        // Escaped slashes would double a photo of mostly "/" in base64 past the padding.
        encoder.outputFormatting = .withoutEscapingSlashes
        let json = try encoder.encode(self)
        guard json.count <= Self.paddedBytes else { throw ContentProtectionError.malformed }
        return json + Data(repeating: 0x20, count: Self.paddedBytes - json.count)
    }

    /// Reads an opened card. A name past the limit or a photo that isn't a small image is dropped.
    static func decoded(_ data: Data) -> Self? {
        guard data.count == paddedBytes,
              let card = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        let name = card.name?.trimmedNonEmpty.flatMap {
            $0.count <= nameLimit && $0.utf8.count <= nameBytes ? $0 : nil
        }
        let photo = card.photo.flatMap {
            $0.count <= photoLimit && ProfilePhotoImageService.isDecodableImage($0) ? $0 : nil
        }
        let checked = Self(name: name, photo: photo)
        return checked.isEmpty ? nil : checked
    }

    /// A small JPEG of a profile photo, shrunk until it fits the card.
    static func thumbnail(of data: Data) async -> Data? {
        for (pixels, quality) in [(240, 0.72), (180, 0.6), (128, 0.5)] {
            guard let image = await MemoryImageDecoding.downsample(data, maxPixelSize: pixels),
                  let jpeg = image.jpegData(compressionQuality: quality) else { return nil }
            if jpeg.count <= photoLimit { return jpeg }
        }
        return nil
    }

    /// Drops whole characters from the end until the name fits `nameBytes`.
    private static func limited(_ name: String) -> String {
        var name = name
        while name.utf8.count > nameBytes { name.removeLast() }
        return name
    }
}
