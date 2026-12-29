import ImageIO
import UIKit

/// Some apps hand over a picture they have in memory, without a file. iOS then gives an archive of the `UIImage`
/// where a picture file should be, and says that it is a picture.
nonisolated enum HandedPicture {
    /// The picture as a file would hold it, or nil when `file` is a picture as it is.
    static func unarchived(_ file: URL) throws -> Data? {
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetType(source) != nil { return nil }
        // Up to twenty can follow each other.
        return try autoreleasepool {
            let archive = try Data(contentsOf: file, options: .mappedIfSafe)
            if let picture = pictureFile(in: archive) { return picture }
            guard let picture = try NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: archive),
                  let data = picture.heicData()
            else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
    }

    /// The archive has the picture as a PNG with its own rotation. Taken out as it is, because opening one of 24
    /// megapixels takes more memory than iOS gives the share menu.
    private static func pictureFile(in archive: Data) -> Data? {
        let list = try? PropertyListSerialization.propertyList(from: archive, format: nil) as? NSDictionary
        let picture = (list?["$objects"] as? NSArray)?.lazy.compactMap { $0 as? NSData }.first {
            CGImageSourceCreateWithData($0, nil).flatMap(CGImageSourceGetType) != nil
        }
        // `as Data` would copy it, and it can be 30 MB.
        return picture.map { file in
            Data(
                bytesNoCopy: UnsafeMutableRawPointer(mutating: file.bytes), count: file.length,
                deallocator: .custom { _, _ in withExtendedLifetime(file) {} })
        }
    }
}
