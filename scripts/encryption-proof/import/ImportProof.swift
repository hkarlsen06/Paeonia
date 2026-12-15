import Foundation

nonisolated struct Setup: Decodable {
    let owner, partner, couple, thread, answer, question, instance, letter: UUID
    let next: UUID?
    let capacity: Bool
    let marker, otherNote: String
    let home: String
}

@main
struct ImportProof {
    static func main() async {
        var step = "fixture"
        do {
            let setup = try JSONDecoder().decode(Setup.self, from: ImportTransport.exchange(["event": "setup"]))
            let home = URL(filePath: setup.home, directoryHint: .isDirectory)
            step = "mutual verification"
            let (alice, bob) = try await pair(setup, home: home)
            step = "permission before begin"
            try await requireClosed(alice)
            step = "lost page"
            try await importWithRetry(alice)
            step = "permission after completion"
            try await requireClosed(alice)
            try await checkReceipt(alice, bob)
            step = "personal names"
            try await checkNames(alice, bob)
            step = "shared content"
            try await checkShared(bob, setup)
            step = "daily release"
            try await checkDaily(alice, bob, setup)
            step = "first day and letters"
            try await checkPrivateAndGated(alice, bob, setup)
            step = "visits and call plans"
            try await checkPlanning(bob, setup)
            if setup.capacity {
                step = "full device list"
                try await renewDevices(alice, bob, setup, home)
            } else if let next = setup.next {
                step = "change of partner"
                let carol = try TestPhone("next", user: next, home: home)
                try await changePartner(alice, bob, carol, setup, home)
            } else {
                step = "closed account export"
                try await checkClosedExport(alice, setup, home)
            }
            _ = try ImportTransport.exchange(["event": "passed"])
        } catch {
            // A boundary failure is useful evidence. Avoid dumping payloads, proofs or key material.
            let label = (error as? Failure)?.step ?? String(describing: type(of: error))
            FileHandle.standardError.write(Data("Import proof failed during \(step) (\(label))\n".utf8))
            exit(1)
        }
    }

    private static func pair(_ setup: Setup, home: URL) async throws -> (TestPhone, TestPhone) {
        try verify(URL.cachesDirectory.path.hasPrefix(home.path + "/"), "isolated media staging")
        let alice = try TestPhone("owner", user: setup.owner, home: home)
        let bob = try TestPhone("partner", user: setup.partner, home: home)
        for phone in [alice, bob] {
            try await verify(phone.update() == .setup, "fresh installation")
            try await phone.update(.create)
        }
        try await confirmPair(alice, bob, couple: setup.couple)
        return (alice, bob)
    }

    static func confirmPair(_ alice: TestPhone, _ bob: TestPhone, couple: UUID) async throws {
        guard case .verify(let first) = try await alice.update(),
              case .verify(let second) = try await bob.update(), first != second else {
            throw Failure("both codes")
        }
        try await alice.update(.verify(code: second))
        try await bob.update(.verify(code: first))
        for phone in [alice, bob] {
            try await verify(phone.update() == .ready, "confirmed pair")
            try verify(try phone.client.encryption.requireIdentity().coupleID == couple, "verified relationship")
        }
    }

    static func requireClosed(_ alice: TestPhone) async throws {
        let proof = try LegacyAuthorization.proof("read", encryption: alice.client.encryption)
        do {
            let _: LegacyImportPage = try await alice.client.query("legacyImport:read_page", args: ["proof": proof])
            throw Failure("read was admitted outside import")
        } catch PaeoniaConvexError.server {}
    }

    private static func checkReceipt(_ alice: TestPhone, _ bob: TestPhone) async throws {
        let state = try await EncryptionGateway(client: alice.client).directory()
        let peer = try await EncryptionGateway(client: bob.client).directory()
        try verify(state.account.importRevision != nil && state.account.importPhase == nil, "completed receipt")
        try verify(peer.partner?.importRevision == state.account.importRevision, "partner refresh token")
        try verify(peer.partner?.importPhase == nil && peer.account.importPhase == "offered", "private choice")
    }

    static func importWithRetry(_ alice: TestPhone) async throws {
        let owner = try alice.client.encryption.requireIdentity()
        var first: [LegacyImportProgress] = []
        do {
            _ = try await alice.client.importEarlierData(for: owner) { first.append($0) }
            throw Failure("missing injected lost response")
        } catch let error as URLError where error.code == .networkConnectionLost {}
        try verify(first.last?.converted == 2, "first message page")
        var retry: [LegacyImportProgress] = []
        let remaining = try await alice.client.importEarlierData(for: owner) { retry.append($0) }
        try verify(retry.first?.converted == 14, "resume after committed page")
        let counts = retry.map(\.converted)
        try verify(counts == counts.sorted() && counts.last == 28, "distinct converted rows")
        try verify(retry.last?.processingFiles == true && remaining == 0, "text and media completion")
    }
}
