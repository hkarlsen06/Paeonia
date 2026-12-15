// The app target compiles every file in this folder that its project exception
// list does not name. Only the extension refreshes, so the flag keeps these
// types out of the app.
#if WIDGET_EXTENSION
import Foundation

extension PaeoniaWidgetRefreshService {
    enum RefreshError: Error {
        case missingConfiguration
        case notSignedIn
        case unavailableAppGroup
        /// The user signed out or the app purged the widget during the refresh.
        case privacyChanged
    }
}

/// What a widget refresh started with: the privacy epoch, which the app bumps before it deletes
/// the widget files, and who was signed in. A refresh shows nothing once either has changed.
struct WidgetRefreshEpoch {
    // Must match `WidgetCanvasService.widgetPrivacyEpochKey` in the app.
    private static let privacyEpochKey = "paeonia.widget.privacyEpoch"

    private let privacyEpoch: Int
    private let signIn: PaeoniaClerk.RefreshSignIn

    init(signIn: PaeoniaClerk.RefreshSignIn) {
        privacyEpoch = Self.currentPrivacyEpoch()
        self.signIn = signIn
    }

    @MainActor var isCurrent: Bool {
        Self.currentPrivacyEpoch() == privacyEpoch && signIn.isCurrent
    }

    private static func currentPrivacyEpoch() -> Int {
        UserDefaults(suiteName: PaeoniaWidgetRefreshService.appGroupIdentifier)?.integer(forKey: privacyEpochKey) ?? 0
    }
}
#endif
