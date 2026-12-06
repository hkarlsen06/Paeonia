import Foundation

/// The Cloudflare Worker that answers when Convex is down: map tiles and the app's open or closed status.
nonisolated enum PaeoniaRelay {
    static let baseURL = URL(string: "https://relay.paeonia.no")!
}
