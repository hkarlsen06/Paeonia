import Foundation

nonisolated struct ProfilePhotoRequest: Hashable, Sendable {
    let assetID: UUID
    let ownerID: UUID?
    let cacheID: UUID
    var cacheKey: MediaCacheKey?

    static func current(
        _ assetID: UUID, ownerID: UUID?, encryption: PaeoniaEncryption
    ) -> ProfilePhotoRequest? {
        let context = MediaReadContext(.profile, parentID: ownerID, authorID: ownerID)
        guard let key = context.cacheKey(for: assetID, encryption: encryption) else { return nil }
        return ProfilePhotoRequest(assetID: assetID, ownerID: ownerID, cacheID: key.id, cacheKey: key)
    }
}

nonisolated protocol ProfilePhotoFetching: Sendable {
    func request(for assetID: UUID, ownerID: UUID?) -> ProfilePhotoRequest?
    func fetch(_ request: ProfilePhotoRequest, using downloader: any ProfilePhotoDataDownloading) async throws
        -> ProfilePhotoDownload?
}

nonisolated final class ProfilePhotoURLService: @unchecked Sendable, ProfilePhotoFetching {
    private let client: PaeoniaConvexClient
    private let expiresInSeconds = 3_600

    nonisolated init(client: PaeoniaConvexClient) {
        self.client = client
    }

    nonisolated static func live() throws -> ProfilePhotoURLService {
        let client = try PaeoniaConvexClientProvider.shared.client()
        return ProfilePhotoURLService(client: client)
    }

    nonisolated func request(for assetID: UUID, ownerID: UUID?) -> ProfilePhotoRequest? {
        ProfilePhotoRequest.current(assetID, ownerID: ownerID, encryption: client.encryption)
    }

    @concurrent
    func fetch(_ request: ProfilePhotoRequest, using downloader: any ProfilePhotoDataDownloading) async throws
        -> ProfilePhotoDownload? {
        let context = MediaReadContext(.profile, parentID: request.ownerID, authorID: request.ownerID)
        let link = try await MediaLinkPacing.shared.run { [client, expiresInSeconds] in
            try await client.authorizedMedia(
                for: request.assetID, use: .attachment(context), expiresInSeconds: expiresInSeconds
            )
        }
        guard let link else { return nil }
        let response = try await downloader.download(from: link.url)
        if let code = response.statusCode, code != 200 { return ProfilePhotoDownload(data: Data(), statusCode: code) }
        return try ProfilePhotoDownload(data: link.open(response.data), statusCode: response.statusCode)
    }
}
