#if DEBUG
import UIKit

/// Stands in for the live camera, which a simulator lacks: `-paeonia-scenario-camera-picture <path>`
/// shows the photo in the viewfinder, and the shutter takes it.
enum DeveloperCameraPicture {
    static let data: Data? = UserDefaults.standard.string(forKey: "paeonia-scenario-camera-picture")
        .flatMap { try? Data(contentsOf: URL(filePath: $0)) }
    static let image: UIImage? = data.flatMap(UIImage.init(data:))
    /// `-paeonia-scenario-camera-sending fails` is a phone too full to save what it sends.
    /// `offline` is one without a connection, as far as the camera's line after Send goes.
    static let sending: String? = UserDefaults.standard.string(forKey: "paeonia-scenario-camera-sending")
}
#endif
