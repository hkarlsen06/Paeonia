import Foundation
import notify

extension ShareFolder {
    /// One each time the share menu leaves a parcel while the app is open.
    static var handedOver: AsyncStream<Void> {
        AsyncStream { continuation in
            var token: Int32 = 0
            notify_register_dispatch(notification, &token, .main) { _ in continuation.yield() }
            continuation.onTermination = { [token] _ in notify_cancel(token) }
        }
    }
}
