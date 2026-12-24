import CryptoKit
import Foundation

extension EncryptionCoordinator {
    package func unlock(_ directory: EncryptionDirectory, allowEnrollment: Bool) async throws -> EncryptionResolution {
        guard let record = try directory.account.current() else {
            guard try vault.pins().isEmpty, try !vault.containsRecoveryItem() else {
                throw ContentProtectionError.revoked
            }
            return EncryptionResolution(.init(phase: .setup))
        }
        try directory.account.checkAncestry(vault.pins())
        guard let endpoint = try localEndpoint(record) else {
            if allowEnrollment, pending == nil, let receipt = try vault.activeApproval(replacing: record) {
                return try await resumeApproval(receipt, owner: record, directory: directory)
            }
            return try recovery(directory)
        }
        if !directory.account.devices.contains(where: { $0.id == endpoint.keys.id }) {
            return try await addInstallation(endpoint, owner: directory.account, allowEnrollment: allowEnrollment)
        }
        if directory.account.signedOut?.contains(endpoint.keys.id) == true, !signingOut() {
            // Signed in again with the keys it kept at sign-out. If this fails,
            // the next check lists it again. Opening must not wait for it.
            let presence = try InstallationPresence(
                .signedIn, user: vault.user, archive: record.archiveID, device: endpoint.keys.id,
                key: endpoint.keys.signing
            )
            try? await remote.resume(presence)
        }
        if !endpoint.cloud, try vault.createdHere(record) {
            try directory.verifiedOwner(endpoint.archive, installation: endpoint.keys)
            // A lost response may have left only the on-device setup record.
            // Never upload a replacement key after an explicit device removal.
            do {
                try rememberOwner(directory.account, cloud: true)
                try vault.save(endpoint.secret, for: record.archiveID, synchronized: true)
            } catch ContentProtectionError.locked {
                return try await verified(directory, endpoint: endpoint)
            }
            return try await verified(directory, endpoint: Endpoint(
                archive: endpoint.archive, keys: endpoint.keys, secret: endpoint.secret, cloud: true
            ))
        }
        return try await verified(directory, endpoint: endpoint)
    }

    private func addInstallation(
        _ endpoint: Endpoint, owner: EncryptionPerson, allowEnrollment: Bool
    ) async throws -> EncryptionResolution {
        let record = endpoint.archive.account
        if try owner.requiresRenewal(record) {
            return EncryptionResolution(.init(phase: .renewDevices(archive: record.archiveID)))
        }
        guard allowEnrollment else { throw ContentProtectionError.unverified }
        let proposal = try DeviceProposal(installation: endpoint.keys, for: record, scope: .personal)
        let request = try await remote.request(proposal)
        try await enroll(request, archive: endpoint.archive, keys: endpoint.keys, secret: endpoint.secret)
        return try await unlock(fetch(), allowEnrollment: false)
    }

    func requireInstallation(in directory: EncryptionDirectory, account: EncryptionAccount?) throws -> Endpoint {
        guard let account, let endpoint = try localEndpoint(account) else { throw ContentProtectionError.missingKey }
        try directory.verifiedOwner(endpoint.archive, installation: endpoint.keys)
        return endpoint
    }

    func localEndpoint(_ account: EncryptionAccount) throws -> Endpoint? {
        let target = account.archiveID
        let cloud = try vault.secret(for: target, synchronized: true)
        let local = try vault.secret(for: target, synchronized: false)
        if let local, let cloud, local != cloud { throw ContentProtectionError.conflictingRevision }
        guard let secret = local ?? cloud else { return nil }
        let archive = try PersonalArchive.recover(account, userID: vault.user, secret: secret)
        let keys = try vault.installation(for: target) ?? InstallationKeys()
        return Endpoint(archive: archive, keys: keys, secret: secret, cloud: cloud != nil)
    }

    package func stage(_ archive: PersonalArchive, keys: InstallationKeys, secret: SymmetricKey) throws {
        try Task.checkCancellation()
        let id = archive.account.archiveID
        try vault.install(keys, for: id)
        try vault.save(secret, for: id, synchronized: false)
    }

    package func enroll(
        _ request: EncryptionRequest, archive: PersonalArchive, keys: InstallationKeys, secret: SymmetricKey
    ) async throws {
        let enrollment = try DeviceEnrollment(request: request, archive: archive, installation: keys)
        try stage(archive, keys: keys, secret: secret)
        try await remote.enroll(enrollment)
        pending = nil
    }

    /// At the limit we still have to recover even if every prior phone is
    /// gone. Confirm the exact owner, certify the rotation signer using the
    /// recovered account, and never activate that signer as a 33rd device.
    package func renewDevices(archive id: UUID, directory: EncryptionDirectory) async throws {
        let owner = directory.account
        guard pending == nil, let current = try owner.current(), current.archiveID == id,
              let endpoint = try localEndpoint(current),
              !owner.devices.contains(where: { $0.id == endpoint.keys.id }),
              try owner.requiresRenewal(current) else {
            throw ContentProtectionError.staleRevision
        }
        try rememberOwner(owner, cloud: endpoint.cloud)
        try vault.record(EncryptionPin(owner: current), synchronize: endpoint.cloud)
        let witness = try endpoint.archive.certify(endpoint.keys)
        try vault.keepWitness(witness, synchronize: false)
        let next = try endpoint.archive.rotated(retaining: directory.coupleID)
        try await replace(
            current, with: next, keys: InstallationKeys(), reason: .rotate(endpoint.keys), witness: witness
        )
    }
}

nonisolated extension EncryptionPerson {
    /// A count reported by the service is insufficient to offer a reset.
    /// Require a full set of distinct, owner-approved active installations.
    func requiresRenewal(_ owner: EncryptionAccount) throws -> Bool {
        let devices = devices.filter { $0.archiveID == owner.archiveID }
        guard devices.count >= 32 else { return false }
        guard devices.count == 32, userID == owner.userID,
              Set(devices.map(\.id)).count == devices.count,
              Set(devices.map(\.signingKey)).count == devices.count,
              Set(devices.map(\.agreementKey)).count == devices.count else {
            throw ContentProtectionError.wrongContext
        }
        for device in devices { _ = try device.verified(under: owner) }
        return true
    }
}
