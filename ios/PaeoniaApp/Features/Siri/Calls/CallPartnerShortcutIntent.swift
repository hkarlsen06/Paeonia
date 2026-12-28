import AppIntents
import Foundation

// App Intents metadata uses literal localization keys for compile-time extraction.
// swiftlint:disable no_raw_localization_keys

/// Partner-only entity for Siri and Shortcuts call phrases, so Siri learns the nickname through
/// `PaeoniaChatShortcuts.updateAppShortcutParameters()`. Holds only the name Siri needs and
/// answers under App Lock as `ChatPersonQuery` does; App Lock still covers the app before any call
/// starts.
struct CallPartnerEntity: AppEntity {
    @available(iOS 27.3, *)
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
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
        let partners = await suggestedEntities()
        // Apple doesn't say what a saved shortcut runs with once its person is gone. If that is nobody, it
        // would call the partner of today, so it keeps the id and the app refuses the call.
        return identifiers.map { id in
            partners.first { $0.id == id } ?? CallPartnerEntity(id: id, name: CallPartner.neutralName)
        }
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

extension CallPartnerEntity? {
    /// A shortcut without a person calls whoever is the partner now.
    func request(video: Bool) -> CallStartRequest {
        CallStartRequest(video: video, source: .appShortcut, callee: map { .partner($0.id) })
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
        CallStartRequests.shared.leave(partner.request(video: false))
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
        CallStartRequests.shared.leave(partner.request(video: true))
        return .result()
    }
}

// swiftlint:enable no_raw_localization_keys
