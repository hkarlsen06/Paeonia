import Foundation
import Intents

/// A call the system asks the app to start: a tap on a Paeonia call in the Phone app's Recents, or
/// a call the Siri call handler (`PaeoniaSiriCalls`) passed on. iOS hands it over as a user
/// activity whose type is the name of the intent's class. Recents sends the two older types to an
/// app that declares no call intent, as an iPhone on iOS 27 did on 2026-11-22
/// (`docs/features/calling.md`, the Recents decision), and may send any of the three.
nonisolated struct CallBack: Equatable, Sendable {
    private static let voiceOrVideoType = "INStartCallIntent"
    private static let voiceType = "INStartAudioCallIntent"
    private static let videoType = "INStartVideoCallIntent"

    let video: Bool
    /// Contacts can send a different email address from the same card.
    let handle: String?
    let contactID: String?

    /// Nil for an activity that asks for no call.
    init?(activityType: String, intent: INIntent?) {
        switch activityType {
        case Self.voiceOrVideoType:
            video = (intent as? INStartCallIntent)?.callCapability == .videoCall
        case Self.voiceType:
            video = false
        case Self.videoType:
            video = true
        default:
            return nil
        }
        let person = Self.contacts(of: intent)?.first
        handle = person?.personHandle?.value
        contactID = person?.contactIdentifier
    }

    /// All three intents list who to call in `contacts`. The two older classes are deprecated
    /// since iOS 13, so the list is read by its name instead of through them.
    private static func contacts(of intent: INIntent?) -> [INPerson]? {
        guard let intent, intent.responds(to: NSSelectorFromString("contacts")) else { return nil }
        return intent.value(forKey: "contacts") as? [INPerson]
    }
}
