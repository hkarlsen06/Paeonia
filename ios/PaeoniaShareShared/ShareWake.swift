import Foundation

/// Asks iOS to start Paeonia, so what was shared is sent without the person opening it.
///
/// iOS starts an app when a background download that its extension began is done. While the extension still runs,
/// iOS tells that instead, so there are several downloads, each later than the one before, and the app stops the
/// rest once it has the parcel. A download is our own server's version number, a few bytes. The server sees the
/// phone's address and the time, as with every request, and not who it is. Nothing else in the app asks for that
/// number, so the server can tell that something was shared, but not what, where to or by whom.
nonisolated enum ShareWake {
    /// Begins the name of every download.
    static let prefix = "no.paeonia.app.share-wake."
    /// Seconds after the share.
    private static let delays: [TimeInterval] = [3, 30, 180, 900]

    static func request(for parcel: UUID) {
        guard let url = URL(string: "https://api.paeonia.no/version") else { return }
        var request = URLRequest(url: url)
        // iOS would tell the name of the share menu's process and the person's languages.
        request.setValue("Paeonia", forHTTPHeaderField: "User-Agent")
        request.setValue("*", forHTTPHeaderField: "Accept-Language")
        for (index, delay) in delays.enumerated() {
            let session = session(name(parcel, index))
            let task = session.downloadTask(with: request)
            task.earliestBeginDate = .now.addingTimeInterval(delay)
            task.countOfBytesClientExpectsToSend = 300
            task.countOfBytesClientExpectsToReceive = 1_000
            task.resume()
            session.finishTasksAndInvalidate()
        }
    }

    /// The app has the parcel, or the person signed out or left the couple.
    static func cancel(for parcel: UUID) {
        for index in delays.indices { end(name(parcel, index)) }
    }

    /// iOS started the app for this one. Throws away what it downloaded.
    static func end(_ identifier: String) { session(identifier).invalidateAndCancel() }

    private static func name(_ parcel: UUID, _ index: Int) -> String { "\(prefix)\(parcel.uuidString).\(index)" }

    private static func session(_ identifier: String) -> URLSession {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sharedContainerIdentifier = ShareFolder.appGroup
        configuration.sessionSendsLaunchEvents = true
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }
}
