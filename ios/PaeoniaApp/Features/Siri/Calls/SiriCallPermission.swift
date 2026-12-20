import Intents
import UIKit

/// Asks iOS once whether Paeonia may answer Siri, after a call that went ends and the question
/// about the partner's card in Contacts has had its turn after an earlier call.
/// iOS keeps "Use with Siri requests" off for every app until the app asks, and while it is off
/// "Call Robin in Paeonia" goes to Siri's own contact lookup and never reaches the call handler
/// (`PaeoniaSiriCalls`). Right after a call the question makes sense to the person (the
/// developer's choice, 2026-11-22). It waits for the system call screen to go, asks only with the
/// app on screen, and tries again after the next call when the app was not.
@MainActor
enum SiriCallPermission {
    private static let askedKey = "paeonia.siri.askedAfterCall"
    /// Long enough for the ended screen and the system call UI to leave.
    private static let delay: Duration = .seconds(2.5)

    static func askAfterCall() {
        guard !UserDefaults.standard.bool(forKey: askedKey),
              INPreferences.siriAuthorizationStatus() == .notDetermined
        else { return }
        let interaction = AppInteraction.generation
        Task {
            try? await Task.sleep(for: delay)
            guard interaction == AppInteraction.generation, UIApplication.shared.applicationState == .active,
                  INPreferences.siriAuthorizationStatus() == .notDetermined
            else { return }
            UserDefaults.standard.set(true, forKey: askedKey)
            INPreferences.requestSiriAuthorization { _ in }
        }
    }
}
