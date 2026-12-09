import Foundation
import Intents
import OSLog

/// Answers Siri when a person asks it to call in Paeonia, such as "Ring Henrik i Paeonia". Siri
/// knows Paeonia as a calling app from its calls, and without a handler it looked the name up in
/// Contacts and Maps and placed an ordinary phone call (`docs/features/calling.md`, "Siri").
///
/// A couple has one partner, so every call asked of Paeonia is a call to them, whatever name Siri
/// heard. The handler places no call. It hands the call to the app as a user activity, and the
/// app starts it through its start path (`CallBack`). The extension's `Info.plist` asks for an
/// unlocked phone first, because the app starts a call only while it is open on screen.
final class CallIntentHandler: INExtension, INStartCallIntentHandling {
    /// The same log as the app's start path, so one predicate shows a Siri call from end to end.
    private static let log = Logger(subsystem: "no.paeonia.app", category: "CallStart")

    /// The partner as Siri says and shows them, or nil when signed out or unpaired. The handle's
    /// value is the name calls show, which the app checks before it rings
    /// (`CallPartner.answersCallBack`).
    private var partner: INPerson? {
        guard let partner = CallPartnerCache.read(.partner) else { return nil }
        return INPerson(
            personHandle: INPersonHandle(value: partner.name, type: .unknown), nameComponents: nil,
            displayName: partner.name, image: nil, contactIdentifier: nil, customIdentifier: nil)
    }

    func resolveContacts(
        for intent: INStartCallIntent, with completion: @escaping ([INStartCallContactResolutionResult]) -> Void
    ) {
        let said = intent.contacts?.count ?? 0
        guard let partner else {
            Self.log.notice("Siri asks who to call: no partner, names said=\(said)")
            // Nobody to name. `confirm` then says the app must be opened.
            completion([.notRequired()])
            return
        }
        Self.log.notice("Siri asks who to call: the partner, names said=\(said)")
        completion([.success(with: partner)])
    }

    func resolveCallCapability(
        for intent: INStartCallIntent, with completion: @escaping (INStartCallCallCapabilityResolutionResult) -> Void
    ) {
        completion(.success(with: intent.callCapability == .videoCall ? .videoCall : .audioCall))
    }

    func confirm(intent: INStartCallIntent, completion: @escaping (INStartCallIntentResponse) -> Void) {
        let canCall = partner != nil
        Self.log.notice("Siri confirms the call: has partner=\(canCall)")
        completion(INStartCallIntentResponse(code: canCall ? .ready : .failureRequiringAppLaunch, userActivity: nil))
    }

    func handle(intent: INStartCallIntent, completion: @escaping (INStartCallIntentResponse) -> Void) {
        guard partner != nil else {
            Self.log.notice("Siri call stopped: no partner")
            completion(INStartCallIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil))
            return
        }
        let isVideo = intent.callCapability == .videoCall
        Self.log.notice("Siri hands the call to the app: video=\(isVideo)")
        // Siri adds the intent to the activity, and the app reads who and whether video from it.
        let activity = NSUserActivity(activityType: String(describing: INStartCallIntent.self))
        completion(INStartCallIntentResponse(code: .continueInApp, userActivity: activity))
    }
}
