import Foundation

extension Partner {
    private struct Plan: Codable {
        let couple: UUID?
        let partner: UUID?
        let epoch: UUID?
        let device: UUID
        let greeting: SyncClientOperation
        let media: ReviewMedia.Plan
        let until: Date
    }

    var purchase: Bool { FileManager.default.fileExists(atPath: root.appending(path: "purchase").path) }

    private func plan(for identity: EncryptionIdentity, create: Bool) throws -> Plan {
        let file = root.appending(path: "plan")
        if create, !FileManager.default.fileExists(atPath: file.path) {
            let plan = Plan(
                couple: identity.coupleID, partner: identity.partnerID, epoch: identity.epochID,
                device: identity.deviceID,
                greeting: .init(clientID: UUID(), clientSequence: 1),
                media: .init(), until: .now.addingTimeInterval(86_400)
            )
            try JSONEncoder().encode(plan).write(to: file, options: .withoutOverwriting)
        }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: file))
        guard plan.couple == identity.coupleID, plan.partner == identity.partnerID,
              plan.epoch == identity.epochID, plan.device == identity.deviceID else { throw Refusal.pair }
        return plan
    }

    // Run the same invitation checks as sharing, without permission to issue,
    // replace or discard anything when the vault is incomplete.
    private nonisolated struct ExistingCredentials: EncryptionStorage {
        let storage: any EncryptionStorage

        func read(_ name: String, synchronized: Bool) throws -> Data? {
            try storage.read(name, synchronized: synchronized)
        }

        func names(synchronized: Bool) throws -> [String] {
            try storage.names(synchronized: synchronized)
        }

        func insert(_ value: Data, name: String, synchronized: Bool) throws {
            throw Refusal.invitation
        }
    }

    // An exclusive lock from "serve ready" asks for fresh evidence on the next poll.
    // Don't repeat the extra queries while nobody is checking.
    private func readiness(_ link: PrivatePairingInvitation, reviewer: UUID, checked: Date) async throws {
        guard !purchase, launch.profile.completed != nil else { return }
        let file = try FileHandle(forReadingFrom: root.appending(path: "reviewer"))
        defer { try? file.close() }
        guard lockf(file.fileDescriptor, F_TEST, 0) == -1, errno == EACCES || errno == EAGAIN else { return }

        let access: [Launch.Access] = try await client.query("access:get_access_snapshot")
        guard access.count == 1, access[0].relationship == nil, access[0].grant.entitled,
              access[0].grant.source == "review_grant", access[0].grant.status == "active",
              let end = access[0].grant.end, end > .now else { return }
        let directory = try await coordinator.fetch()
        guard directory.coupleID == nil, let owner = try directory.account.current(),
              link.matches(accountHash: owner.transcript.transcriptHash) else { return }
        _ = try await coordinator.requireInstallation(in: directory, account: owner)
        let store = EncryptionInvitationStore(ExistingCredentials(storage: vault.storage))
        let saved = try store.share(
            id: link.id, code: link.code, expiresAt: link.expiresAt, accountHash: owner.transcript.transcriptHash
        )
        guard try saved.url == link.url else { return }

        struct Receipt: Encodable {
            let checked, expires: TimeInterval
            let target: String
        }
        let target = try "\(vault.user.encryptionID)\n\(reviewer.encryptionID)\n\(link.url.absoluteString)"
        let receipt = Receipt(
            checked: checked.timeIntervalSince1970,
            expires: min(end, link.expiresAt).timeIntervalSince1970,
            target: target.transcriptHash
        )
        let folder = client.deploymentURL.scheme == "http" ? root : URL(filePath: "/tmp")
        try JSONEncoder().encode(receipt).write(to: folder.appending(path: "review-ready"), options: .atomic)
    }

    private func acceptedInvitation(for reviewer: UUID, once: Bool) async throws -> PrivatePairingInvitation? {
        let text = try String(contentsOf: root.appending(path: "invitation"), encoding: .utf8)
        guard let url = URL(string: text) else { throw Refusal.invitation }
        let link = try PrivatePairingInvitation(url: url)
        let gateway = LivePairingGateway(client: client)
        let refresh = ContinuousClock.now + .seconds(260)
        repeat {
            let checked = Date.now
            let result = try await gateway.validateInvite(inviteID: link.id, inviteCode: link.code)
            guard result.inviteID == link.id else { throw Refusal.invitation }
            if result.status == .accepted { return link }
            guard result.status == .pending else { throw Refusal.invitation }
            if let expiry = result.expiresAt, expiry > .now, abs(expiry.timeIntervalSince(link.expiresAt)) <= 1 {
                try? await readiness(link, reviewer: reviewer, checked: checked)
            }
            if once { return nil }
            try await Task.sleep(for: .seconds(6))
        } while ContinuousClock.now < refresh
        return nil
    }

    func respond(to reviewer: UUID) async throws -> Int32 {
        guard let link = try await acceptedInvitation(for: reviewer, once: client.deploymentURL.scheme == "http")
        else { return 75 }
        // The app can accept after this process signed in.
        let current: Launch = try await client.mutation("identity:launch")
        guard let pair = current.access.relationship, pair.partner == reviewer, pair.status == "active"
        else { throw Refusal.pair }
        try await verifyTarget(reviewer, couple: pair.id, link: link, grant: current.access.grant)
        let state = try await resolve()
        if state.automaticCheck == .invitation, state.waitingForInviteProposal { return 75 }
        let identity = try client.encryption.requireOnlineIdentity()
        guard state.checkedPair?.method == .invitation, state.phase == .ready,
              identity.coupleID == pair.id, identity.partnerID == reviewer, identity.epochID != nil else {
            throw Refusal.pair
        }
        try await seed(identity, couple: pair.id)
        return 0
    }

    private func verifyTarget(
        _ reviewer: UUID, couple: UUID, link: PrivatePairingInvitation, grant: Launch.Grant
    ) async throws {
        let directory = try await EncryptionGateway(client: client).directory()
        guard directory.partner?.userID == reviewer, directory.coupleID == couple,
              directory.privateInvite?.id == link.id, directory.privateInvite?.inviterID == vault.user,
              directory.privateInvite?.joinerID == reviewer else { throw Refusal.invitation }
        if purchase {
            guard !grant.entitled, grant.source == "review_grant", grant.period == "monthly",
                  grant.status == "expired" else { throw Refusal.grant }
        } else {
            guard grant.entitled, grant.source == "review_grant" else { throw Refusal.grant }
        }
    }

    private func seed(_ identity: EncryptionIdentity, couple: UUID) async throws {
        let plan = try plan(for: identity, create: true)
        guard plan.until > .now else { throw Refusal.pair }
        try await client.shareProfileNameIfNeeded()
        if purchase { return }
        try await ReviewChat.greet(client, couple: couple, operation: plan.greeting)
        _ = try await ReviewPlay.turn(client: client, openGame: true)
        try await ReviewMedia.send(client: client, couple: couple, assets: assets, directory: root, plan: plan.media)
    }

    func play(with reviewer: UUID, once: Bool) async throws -> Int32 {
        if purchase { return 0 }
        guard let pair = launch.access.relationship, pair.partner == reviewer, pair.status == "active",
              launch.access.grant.entitled, launch.access.grant.source == "review_grant" else { return 0 }
        let state = try await resolve()
        let identity = try client.encryption.requireOnlineIdentity()
        guard state.phase == .ready, state.checkedPair?.method == .invitation,
              identity.partnerID == reviewer, identity.coupleID == pair.id else { throw Refusal.pair }
        let plan = try plan(for: identity, create: false)
        let chat = try ReviewChat(assets: assets, root: root)
        let refresh = ContinuousClock.now + .seconds(280)
        while Date.now < plan.until {
            let game = try await ReviewPlay.turn(client: client, openGame: false)
            try await chat.respond(client, reviewer: reviewer, game: game)
            if ContinuousClock.now >= refresh { return 75 }
            if !once { try await Task.sleep(for: .seconds(4)) }
            guard try await stillPaired(identity) else { return 0 }
            if once { return 75 }
        }
        try await ReviewPlay.leave(client: client)
        return 0
    }

    private func stillPaired(_ identity: EncryptionIdentity) async throws -> Bool {
        let state = try await resolve()
        return try state.phase == .ready && state.checkedPair?.method == .invitation
            && client.encryption.requireOnlineIdentity() == identity
    }
}
