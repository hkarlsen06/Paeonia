import Foundation

extension EncryptionCoordinator {
    @MainActor static func live(
        user: UUID, receivedDirectory: @escaping @MainActor @Sendable (EncryptionDirectory) -> Void
    ) throws -> EncryptionCoordinator {
        let keychain = try EncryptionKeychain(
            user: user, deployment: PaeoniaConvexClientProvider.deploymentURL(in: .main),
            installation: EncryptionKeychain.installationID()
        )
        let client = try PaeoniaConvexClientProvider.shared.client()
        let signIns = OtherDeviceSignIns.current()
        return EncryptionCoordinator(
            vault: EncryptionVault(user: user, storage: keychain),
            remote: EncryptionGateway(client: client, receivedDirectory: receivedDirectory),
            endOtherSignIns: { try await signIns.endOthers() },
            signingOut: { PaeoniaEncryption.shared.isSigningOut }
        )
    }
}
