#if DEBUG
import UIKit

/// Stands in for the live camera, which a simulator lacks: `-paeonia-scenario-camera-picture <path>`
/// shows the photo in the viewfinder, and the shutter takes it.
enum DeveloperCameraPicture {
    static let data: Data? = UserDefaults.standard.string(forKey: "paeonia-scenario-camera-picture")
        .flatMap { try? Data(contentsOf: URL(filePath: $0)) }
    static let image: UIImage? = data.flatMap(UIImage.init(data:))
    /// `-paeonia-scenario-camera-photo slow` is a camera that spends five seconds on the photo, and
    /// `fails` one that has no photo to show for it.
    private static let photo: String? = UserDefaults.standard.string(forKey: "paeonia-scenario-camera-photo")
    /// `black` is a camera that runs and shows nothing.
    static let isBlack = photo == "black"
    /// `-paeonia-scenario-camera-sending fails` is a phone too full to save what it sends.
    /// `offline` is one without a connection, as far as the camera's line after Send goes.
    static let sending: String? = UserDefaults.standard.string(forKey: "paeonia-scenario-camera-sending")

    /// The photo once the camera is done with it. Nil without a stand-in picture.
    static func taken() async -> Data?? {
        guard data != nil else { return nil }
        if photo != nil { try? await Task.sleep(for: .seconds(5)) }
        return .some(photo == "fails" ? nil : data)
    }
}
#endif
