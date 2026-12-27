import SwiftUI

/// Something VoiceOver says by itself about what the app's screens show, such as the partner's answer
/// or a new line in a game. The screens keep following the couple behind the App Lock's cover, so an
/// announcement that comes while the cover is up is skipped, and never said later: the person finds the
/// news on the screen after the unlock.
///
/// Whatever the partner did or wrote is announced through this. A running call says how it goes itself,
/// because the person hears it with the app locked too.
struct ScreenAnnouncement {
    private let text: AttributedString

    init(_ text: String) {
        self.text = AttributedString(text)
    }

    init(_ text: AttributedString) {
        self.text = text
    }

    func post(
        behind lock: AppLockModel = .shared,
        speak: (AttributedString) -> Void = { AccessibilityNotification.Announcement($0).post() }
    ) {
        guard !lock.isCovering else { return }
        speak(text)
    }

    /// Whether VoiceOver may move to something that just appeared, which reads it aloud.
    static var mayMoveFocus: Bool {
        UIAccessibility.isVoiceOverRunning && !AppLockModel.shared.isCovering
    }
}
