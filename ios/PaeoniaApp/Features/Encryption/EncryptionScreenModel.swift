import SwiftUI

/// What the encryption screens show and can do. The view that holds `EncryptionAccess`
/// builds it on every update, so each screen also runs from a fixed state in previews.
struct EncryptionScreenModel {
    var state: EncryptionAccessState
    var activity: EncryptionActivity?
    var isWorking: Bool { activity != nil }
    var deviceChange: EncryptionDeviceChange?
    var lastChecked: Date?
    var needsConnection = false
    private let execute: @MainActor (EncryptionAction) async -> EncryptionAccessIssue?
    var showImport: @MainActor () -> Void = {}
    var deferCloudRecovery: @MainActor (UUID) -> Void = { _ in }
    var keySavedHere: @MainActor (UUID) -> Bool? = { _ in nil }
    var recordMismatch: @MainActor (EncryptionAccessState.VerificationScope) -> Bool = { _ in true }

    /// On the gates, let the actions scroll with this link. A pinned action
    /// can otherwise cover part of its tap target on short screens.
    var deferredSaveDevice: UUID? {
        guard case .later(let device) = state.rotationRecovery else { return nil }
        return device
    }

    @MainActor
    init(access: EncryptionAccess) {
        state = access.state
        lastChecked = access.lastChecked
        needsConnection = access.needsConnection
        activity = access.savingKey ? .savingKey : access.activity
        deviceChange = access.deviceChange
        let session = access.generation
        recordMismatch = { scope in
            session == access.generation && access.recordMismatch(scope)
        }
        execute = { action in
            guard session == access.generation else { return .unavailable }
            return await access.perform(action, userInitiated: true)
        }
        showImport = { access.showImport() }
        deferCloudRecovery = { access.deferCloudRecovery(for: $0) }
        keySavedHere = { device in
            guard session == access.generation, access.activeIdentity?.deviceID == device else { return nil }
            return access.state.cloudRecoveryEnabled
        }
    }

    init(
        state: EncryptionAccessState,
        activity: EncryptionActivity? = nil,
        perform: @escaping @MainActor (EncryptionAction) async -> EncryptionAccessIssue? = { _ in nil }
    ) {
        self.state = state
        self.activity = activity
        execute = perform
    }

    @MainActor @discardableResult
    func perform(_ action: EncryptionAction) async -> EncryptionAccessIssue? {
        await execute(action)
    }

    @MainActor
    func run(_ action: EncryptionAction) {
        guard !isWorking else {
            return
        }
        Task { await perform(action) }
    }
}
