import Foundation

nonisolated protocol DataExportFileDownloading: Sendable {
    func download(
        _ link: DataExportDownloadLink,
        proof: String,
        to directory: URL,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL
}

nonisolated struct URLSessionDataExportDownloader: DataExportFileDownloading {
    func download(
        _ link: DataExportDownloadLink,
        proof: String,
        to directory: URL,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        var request = try Self.request(url: link.url)
        request.setValue(proof, forHTTPHeaderField: "X-Paeonia-Export-Proof")
        let delegate = BytesDelegate(limit: link.byteSize, onBytes: onBytes)
        let (temporary, response) = try await URLSession.paeonia.download(for: request, delegate: delegate)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DataExportServiceError.notAvailable
        }
        let destination = directory.appending(path: UUID().uuidString)
        try DataExportWorkspace.protect(temporary)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    static func request(url: URL) throws -> URLRequest {
        var allowed = url.scheme == "https" && url.host() == "actions.paeonia.no" && (url.port ?? 443) == 443
        #if DEBUG
        // scripts/local-backend uses the Mac's address or the simulator's loopback address.
        if url.scheme == "http", let host = url.host(), let port = url.port, (3_300...3_900).contains(port) {
            let parts = host.split(separator: ".", omittingEmptySubsequences: false)
            let octets = parts.compactMap { UInt8($0) }
            if parts.count == 4, octets.count == 4 {
                allowed = host == "127.0.0.1" || octets[0] == 10 ||
                    (octets[0] == 192 && octets[1] == 168) ||
                    (octets[0] == 172 && (16...31).contains(octets[1]))
            }
        }
        #endif
        guard allowed, url.path() == "/data-export", url.user() == nil, url.password() == nil else {
            throw DataExportServiceError.integrity
        }
        return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    }
}

nonisolated private final class BytesDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let onBytes: @Sendable (Int64) -> Void
    private let limit: Int64

    init(limit: Int64, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.limit = limit
        self.onBytes = onBytes
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesWritten <= limit, totalBytesExpectedToWrite <= limit else {
            downloadTask.cancel()
            return
        }
        onBytes(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // The async download call moves the file itself.
    }
}
