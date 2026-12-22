import Foundation

enum Refusal: Error { case account, grant, invitation, pair, content, configuration }

/// The supervisor reads the session. This client sees one short-lived token on stdin.
@main
struct Partner {
    struct Input: Decodable {
        let stage: String
        let token: String
        let localPort: Int?
    }

    nonisolated struct Launch: Decodable {
        nonisolated struct Profile: Decodable {
            let user: UUID
            let completed: String?
            enum CodingKeys: String, CodingKey {
                case user = "user_id", completed = "onboarding_completed_at"
            }
        }

        nonisolated struct Grant: Decodable {
            let source: String?
            let entitled: Bool
            let end: Date?
            let period: String?
            let status: String?
            enum CodingKeys: String, CodingKey {
                case source, status, entitled = "is_entitled", end = "current_period_end", period = "billing_period"
            }
        }

        nonisolated struct Access: Decodable {
            let grant: Grant
            let relationship: Relationship?
            enum CodingKeys: String, CodingKey {
                case grant = "user_entitlement", relationship = "relationship_state"
            }
        }

        nonisolated struct Relationship: Decodable {
            let id: UUID
            let partner: UUID?
            let status: String
            enum CodingKeys: String, CodingKey {
                case id = "couple_id", partner = "partner_user_id", status = "relationship_status"
            }
        }

        let profile: Profile
        let access: Access
    }

    let root: URL
    let assets: URL
    let client: PaeoniaConvexClient
    let launch: Launch
    let vault: EncryptionVault
    let coordinator: EncryptionCoordinator

    static func report(_ label: String) {
        FileHandle.standardOutput.write(Data((label + "\n").utf8))
    }

    static func main() async {
        umask(0o077)
        do {
            let input = try JSONDecoder().decode(Input.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let instance = try await Partner(input)
            exit(try await instance.run(input))
        } catch let error as Refusal {
            report("Check \(error)")
        } catch is URLError {
            exit(69)
        } catch let error as PaeoniaConvexError {
            report(error.logDescription)
            switch error {
            case .server("53300", _), .server("40001", _), .http(408, _), .http(429, _), .http(500...599, _):
                exit(69)
            default: break
            }
        } catch let error as ContentProtectionError {
            report("Protection failed: \(error)")
        } catch {
            report("Failed processing review state (\(type(of: error)))")
        }
        exit(1)
    }

    init(_ input: Input) async throws {
        root = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
        let endpoint: String
        if let port = input.localPort, (3_300...3_899).contains(port) {
            endpoint = "http://127.0.0.1:\(port)"
            assets = URL(filePath: CommandLine.arguments[0]).resolvingSymlinksInPath()
                .deletingLastPathComponent().appending(path: "assets")
        } else {
            guard input.localPort == nil, root.path == "/state" else { throw Refusal.configuration }
            endpoint = "https://api.paeonia.no"
            assets = URL(filePath: "/app/assets")
        }
        guard let url = URL(string: endpoint), !input.token.isEmpty else { throw Refusal.configuration }
        let keys = PaeoniaEncryption(retries: ContentRetryStore(directory: root.appending(path: "retries")))
        client = PaeoniaConvexClient(deploymentURL: url, encryption: keys) { input.token }
        launch = try await client.mutation("identity:launch")
        let storage = LocalStorage(base: root.appending(path: "vault"), install: "partner")
        vault = EncryptionVault(user: launch.profile.user, storage: storage)
        // The rehearsal's buyer starts over and has no Clerk sessions to end. Alex himself never starts over.
        let isRehearsal = input.localPort != nil
        coordinator = EncryptionCoordinator(
            vault: vault, remote: EncryptionGateway(client: client),
            endOtherSignIns: { if !isRehearsal { throw ContentProtectionError.locked } }
        )
    }

    func run(_ input: Input) async throws -> Int32 {
        #if os(macOS)
        if input.localPort != nil, input.stage.hasPrefix("test-") { return try await exercise(input.stage) }
        #endif
        if input.stage == "prepare" {
            try await prepare()
            return 0
        }
        guard try account("owner") == vault.user else { throw Refusal.account }
        let reviewer = try account("reviewer")
        guard reviewer != vault.user else { throw Refusal.account }
        switch input.stage {
        case "invite":
            try await invite()
            return 0
        case "respond":
            return try await respond(to: reviewer)
        case "play":
            return try await play(with: reviewer, once: input.localPort != nil)
        default: throw Refusal.configuration
        }
    }

    func account(_ name: String) throws -> UUID {
        let value = try String(contentsOf: root.appending(path: name), encoding: .utf8)
        guard let id = UUID(uuidString: value.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Refusal.account
        }
        return id
    }

    @discardableResult
    func resolve(_ action: EncryptionAction = .refresh) async throws -> EncryptionAccessState {
        let result = try await coordinator.resolve(action)
        if let session = result.session { client.encryption.install(session) } else { client.encryption.lock() }
        return result.state
    }

    func prepare() async throws {
        guard launch.access.relationship == nil else { throw Refusal.account }
        let owner = root.appending(path: "owner")
        if FileManager.default.fileExists(atPath: owner.path) {
            guard try account("owner") == vault.user else { throw Refusal.account }
        } else {
            guard launch.profile.completed == nil, try await resolve().phase == .setup else { throw Refusal.account }
            try Data(vault.user.encryptionID.utf8).write(to: owner, options: .withoutOverwriting)
        }
        if try await resolve().phase == .setup { try await resolve(.create) }
        guard try client.encryption.requireOnlineIdentity().coupleID == nil else { throw Refusal.account }
        try await client.seedProfileNameIfAbsent("Alex")
        if launch.profile.completed == nil {
            try await client.mutation("identity:complete_profile_onboarding", args: ["p_time_zone_id": "Europe/Oslo"])
        }
    }

    func invite() async throws {
        let grant = launch.access.grant
        let end = Date.now.addingTimeInterval(30 * 86_400)
        guard launch.profile.completed != nil, launch.access.relationship == nil, grant.entitled,
              grant.source == "review_grant", let expiry = grant.end else { throw Refusal.grant }
        if purchase {
            guard grant.period == "monthly", expiry.timeIntervalSinceNow < 3_600 else { throw Refusal.grant }
        } else if expiry <= end { throw Refusal.grant }
        guard try await resolve().phase == .ready, try client.encryption.requireIdentity().coupleID == nil else {
            throw Refusal.pair
        }
        let invite = try await LivePairingGateway(client: client).createInvite(
            operation: .init(clientID: UUID(), clientSequence: 1), expiresAt: end
        )
        guard let expires = invite.expiresAt, expires > .now else { throw Refusal.invitation }
        let link = try EncryptionInvitationStore(vault.storage).share(
            id: invite.id, code: invite.code, expiresAt: expires,
            accountHash: client.encryption.invitationOwner(vault.user, online: true)
        )
        let file = root.appending(path: "invitation")
        try Data(link.url.absoluteString.utf8).write(to: file, options: .withoutOverwriting)
    }
}
