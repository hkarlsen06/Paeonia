import Foundation

/// The proof accepts only the disposable local backend. It never opens the
/// app's Keychain, uses a personal account or prints credentials or payloads.
nonisolated struct LocalStorage: EncryptionStorage, PrivateInvitationRemoving {
    let base: URL
    let install: String

    private func folder(_ sync: Bool) -> URL {
        base.appending(path: sync ? "test-cloud" : install)
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        let file = folder(synchronized).appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try Data(contentsOf: file)
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        let directory = folder(synchronized)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try value.write(to: directory.appending(path: name), options: .withoutOverwriting)
    }

    func names(synchronized: Bool) throws -> [String] {
        let path = folder(synchronized).path
        if !FileManager.default.fileExists(atPath: path) { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    func removePrivateInvitationItem(named name: String) throws {
        guard EncryptionInvitationStore.isCredential(name), !name.contains("/") else {
            throw ContentProtectionError.wrongContext
        }
        let item = folder(false).appending(path: name)
        if FileManager.default.fileExists(atPath: item.path) { try FileManager.default.removeItem(at: item) }
    }
}

nonisolated struct Login: Decodable, Sendable {
    let id: UUID
    let token: String
}

nonisolated struct Run: Decodable {
    let stage: String
    let host: URL
    let home: URL
    let alice: Login
    let bob: Login
    let marker: String?
    let frame: Data?
    let ciphertext: Data?
    let upgrade: UpgradeProof?
    let testExport: Bool
    let testDevice: Bool
}

nonisolated struct Phone {
    let client: PaeoniaConvexClient
    let coordinator: EncryptionCoordinator
    let replies: ProofReplies
    let storage: LocalStorage

    init(_ login: Login, _ run: Run, _ install: String, independent: Bool = false, store: UUID? = nil) throws {
        guard run.host.host() == "127.0.0.1", run.host.scheme == "http", run.home.isFileURL else {
            throw ContentProtectionError.wrongContext
        }
        let accountRoot = run.home.appending(path: login.id.encryptionID)
        let marker = accountRoot.appending(path: "current")
        let active = try store ?? (FileManager.default.fileExists(atPath: marker.path)
            ? UUID(uuidString: String(contentsOf: marker, encoding: .utf8)) : nil)
        let userHome = active.map { accountRoot.appending(path: $0.encryptionID) } ?? accountRoot
        storage = LocalStorage(base: independent ? userHome.appending(path: "isolated-" + install) : userHome, install: install)
        let retries = ContentRetryStore(directory: userHome.appending(path: install + ".operations"))
        client = PaeoniaConvexClient(
            deploymentURL: run.host, session: run.stage == "private-invite" ? InvitationWire.session : .paeonia,
            encryption: PaeoniaEncryption(retries: retries)
        ) { login.token }
        replies = ProofReplies(client: client)
        coordinator = EncryptionCoordinator(
            vault: EncryptionVault(user: login.id, storage: storage), remote: replies,
            endOtherSignIns: {} // Isolated test identities have no Clerk SDK sessions to remove.
        )
    }

    @discardableResult
    func update(_ action: EncryptionAction = .refresh) async throws -> EncryptionAccessState.Phase {
        try await resolve(action).state.phase
    }

    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionResolution {
        let state = try await coordinator.resolve(action)
        if let session = state.session { client.encryption.install(session) } else { client.encryption.lock() }
        return state
    }

    func saveCurrentKey() async throws {
        try await update(.enableCloudRecovery(device: client.encryption.requireIdentity().deviceID))
    }

    func setup() async throws {
        let state = try await update()
        if state == .setup { try await update(.create) }
        _ = try client.encryption.requireIdentity()
        try await client.mutation("identity:complete_profile_onboarding", args: ["p_time_zone_id": "Europe/Oslo"])
    }
}
