import Foundation

/// Gives `PaeoniaProfilePhotoAvatar` the inviter's photo: the one in the opened card, or
/// else a download from the signed link in the invite preview. Nothing is cached, because
/// the person has not joined yet and the link stops working after about 15 minutes.
nonisolated struct InviterPhotoProvider: ProfilePhotoImageProviding {
    let url: URL?
    var downloader: any ProfilePhotoDataDownloading = URLSessionProfilePhotoDataDownloader()
    /// The photo from the inviter's sealed card, which needs no download.
    var data: Data?

    func profilePhotoData(for _: UUID?, ownerID _: UUID?) async -> Data? {
        if let data { return data }
        guard let url,
              let download = try? await downloader.download(from: url),
              (200..<300).contains(download.statusCode ?? 200),
              ProfilePhotoImageService.isDecodableImage(download.data)
        else {
            return nil
        }

        return download.data
    }
}
