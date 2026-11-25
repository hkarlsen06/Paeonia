import AppIntents
import Foundation

// App Intents metadata uses literal localization keys for compile-time extraction.
// swiftlint:disable no_raw_localization_keys

/// Partner-only entity for Siri and Shortcuts call phrases, so Siri learns the nickname through
/// `PaeoniaChatShortcuts.updateAppShortcutParameters()`. Holds only the name Siri needs and
/// answers under App Lock as `ChatPersonQuery` does; App Lock still covers the app before any call
/// starts.
struct CallPartnerEntity: AppEntity {
    #if SIRI_AI
    @available(iOS 27.3, *)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    #endif
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("siri.calls.partner", table: "Localizable")
    )
    static let defaultQuery = CallPartnerEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation {
        .init(title: "\(name)")
    }
}

struct CallPartnerEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [CallPartnerEntity] {
        await suggestedEntities().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [CallPartnerEntity] {
        await suggestedEntities().filter { $0.name.localizedStandardContains(string) }
    }

    func suggestedEntities() async -> [CallPartnerEntity] {
        guard let couple = await SiriAppContext.shared.access().couple,
              let partnerUserID = couple.partnerUserID
        else {
            return []
        }
        return [CallPartnerEntity(id: partnerUserID, name: couple.partnerName)]
    }

    func defaultResult() async -> CallPartnerEntity? {
        await suggestedEntities().first
    }
}

/// App-only voice call shortcut for Siri and Shortcuts. Opens the app and leaves a start request
/// so `CallOverlayHost` and `CallStarter` run the usual checks once unlocked and paired.
struct CallPartnerShortcutIntent: AppIntent {
    static let title = LocalizedStringResource(
        "siri.calls.voiceTitle", table: "Localizable", comment: "Siri voice call shortcut title."
    )
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: LocalizedStringResource("siri.calls.partner", table: "Localizable"))
    var partner: CallPartnerEntity?

    @MainActor
    func perform() -> some IntentResult {
        CallStartRequests.shared.leave(CallStartRequest(video: false, source: .appShortcut))
        return .result()
    }
}

/// App-only video call shortcut for Siri and Shortcuts. Opens the app and leaves a video start
/// request for `CallOverlayHost` and `CallStarter`.
struct VideoCallPartnerShortcutIntent: AppIntent {
    static let title = LocalizedStringResource(
        "siri.calls.videoTitle", table: "Localizable", comment: "Siri video call shortcut title."
    )
    static let supportedModes: IntentModes = .foreground(.immediate)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: LocalizedStringResource("siri.calls.partner", table: "Localizable"))
    var partner: CallPartnerEntity?

    @MainActor
    func perform() -> some IntentResult {
        CallStartRequests.shared.leave(CallStartRequest(video: true, source: .appShortcut))
        return .result()
    }
}

// swiftlint:enable no_raw_localization_keys
