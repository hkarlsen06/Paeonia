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
            guard let picture = try NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: archive),
                  let data = picture.heicData()
            else { throw CocoaError(.fileReadCorruptFile) }
            return data
        }
    }
}
