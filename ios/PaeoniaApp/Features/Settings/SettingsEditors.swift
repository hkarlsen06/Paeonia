import Foundation

/// The name, photo and nickname a person is changing on You.
///
/// The tabs hold it, not the page. You closes when the person goes back or follows a link, and
/// a save still running has to report, with the edits kept if it failed.
final class SettingsEditors {
    let profile = ProfileEditorViewModel()
    let nickname = PartnerNicknameEditorModel(gateway: PartnerNicknameGatewayFactory.makeDefault())
}

/// Holds the edits for as long as the tabs live. Another account or couple starts without any.
final class SettingsEditorsKeeper {
    private struct Owner: Equatable {
        let userID: UUID?
        let coupleID: UUID?
    }

    private var owner: Owner?
    private var current: SettingsEditors?

    func editors(userID: UUID?, coupleID: UUID?) -> SettingsEditors {
        let owner = Owner(userID: userID, coupleID: coupleID)
        if let current, self.owner == owner { return current }
        let editors = SettingsEditors()
        self.owner = owner
        current = editors
        return editors
    }
}
