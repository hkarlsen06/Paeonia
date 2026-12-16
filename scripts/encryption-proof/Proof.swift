import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct Proof {
    static func require(_ condition: Bool, _ label: String) throws {
        guard condition else { throw Failure(check: label) }
    }

    struct Failure: Error { let check: String }

    static func main() async {
        var step = "read"
        do {
            let config = try JSONDecoder().decode(Run.self, from: FileHandle.standardInput.readDataToEndOfFile())
            let alice = try Phone(config.alice, config, "first")
            let bob = try Phone(config.bob, config, "second")
            if config.stage == "private-invite" {
                step = "private invite"
                try await privateInvite(config, alice, bob)
                return
            }
            if config.stage.hasPrefix("restore") {
                step = config.stage == "restore-export" ? "post-restore export" : "restore rehearsal"
                try await rehearseRestore(config, alice, bob)
                return
            }
            if config.stage == "storage" {
                step = "stored ciphertext readback"
                guard let bytes = config.ciphertext, let jpeg = config.frame, let marker = config.marker,
                      try await bob.update() == .ready else { throw Failure(check: "storage input") }
                let page: Stories = try await bob.client.query("stories:get_stories")
                guard let story = page.stories.first(where: { $0.caption == marker && $0.accessibilityText == marker }),
                      let file = try await bob.client.authorizedMedia(
                        for: story.mediaAssetID, use: .attachment(.init(.story, parentID: story.id, authorID: config.alice.id))
                      ) else { throw Failure(check: "storage metadata") }
                try require(try file.open(bytes) == jpeg, "R2 photo")
                var changed = bytes
                changed[changed.count - 1] ^= 1
                do {
                    _ = try file.open(changed)
                    throw Failure(check: "modified R2 bytes accepted")
                } catch is ContentProtectionError {}
                print("Recipient opened the exact R2 object with the signed Convex descriptor and refused modified bytes")
                return
            }
            if config.stage == "authorize-live" || config.stage == "rotate-reader" {
                step = "live reader approval"
                try await pair(alice, bob)
                if config.stage == "rotate-reader" {
                    try await rotateSigner(bob, partner: alice)
                }
                let reader = try bob.client.encryption.readerProof(for: "stories:get_stories")
                print("READER=" + (reader ?? ""))
                return
            }
            if config.stage == "rotate" {
                step = "queue after rotation"
                try await retryAfterRotation(config, alice, bob)
                return
            }
            if config.stage == "partner" {
                step = "released history"
                try await recoverFromPartner(config, alice, bob)
                return
            }
            if config.stage == "receive" {
                step = "live subscription"
                try await bob.update()
                guard let frame = config.frame, let marker = config.marker else { throw Failure(check: "missing frame") }
                let decoded = try ContentWire.live(frame, path: "stories:get_stories", encryption: bob.client.encryption)
                let page = try PaeoniaConvexClient.decoder.decode(Stories.self, from: decoded)
                try require(page.notes.contains { $0.text == marker }, "live note")
                try require(page.stories.contains { $0.caption == marker && $0.accessibilityText == marker }, "live photo")
                print("Recipient verified live Convex WebSocket note and photo with the Swift subscription reader")
                return
            }
            if config.stage == "setup-first" {
                step = "first vault creation"
                try await alice.setup()
                try require(try await alice.update() == .waitingForPartner, "first partner only")
                let proof = try LegacyAuthorization.proof("begin", encryption: alice.client.encryption)
                do {
                    try await alice.client.mutation("legacyImport:begin", args: ["proof": proof])
                    throw Failure(check: "premature shared import")
                } catch PaeoniaConvexError.server(code: "42501", message: _) {}
                print("First signed vault established")
                return
            }
            if config.stage == "upgrade-import" || config.stage == "upgrade-reopen" {
                step = config.stage
                guard let upgrade = config.upgrade else { throw Failure(check: "upgrade input") }
                try await upgrade.run(config, alice, bob)
                return
            }
            if config.stage == "setup" {
                step = "vault creation"
                try await alice.setup()
                try await bob.setup()
                print("Both signed vaults established through the public API")
                return
            }
            step = "pair"
            try await pair(alice, bob)
            step = "signed 24-hour note"
            let marker = "proof-" + UUID().encryptionID
            let sender = LiveStoriesGateway(client: alice.client)
            let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
            let note = try await sender.setNote(marker, operation: operation)
            try require(note?.text == marker, "sender note")
            let relaunched = try Phone(config.alice, config, "first")
            try await relaunched.update()
            let replay = try await LiveStoriesGateway(client: relaunched.client).setNote(marker, operation: operation)
            try require(note?.createdAt == replay?.createdAt, "stable retry")
            let partner: Stories = try await bob.client.query("stories:get_stories")
            try require(partner.notes.contains { $0.userID == config.alice.id && $0.text == marker }, "recipient note")
            let untrusted = try Phone(config.alice, config, UUID().encryptionID, independent: true)
            try require(try await untrusted.update() == .recovery(partnerAvailable: true), "isolated sign-in")
            do {
                let _: Stories = try await untrusted.client.query("stories:get_stories")
                throw Failure(check: "login alone opened notes")
            } catch ContentProtectionError.locked {
                // No prior installation has been removed. Only ciphertext is available.
            } catch PaeoniaConvexError.server(code: "42501", message: _) {
                // After key replacement the server also requires the new reader.
            }
            print("Note recovered by partner, retry stable, fresh login denied")
            step = "signed chat and quoted reply"
            try await ChatProof.run(alice, bob, marker: marker)
            step = "media"
            let jpeg = try await photo(alice, bob, marker)
            if config.testExport {
                step = "partner note for export exclusion"
                let other = try await LiveStoriesGateway(client: bob.client).setNote(
                    "other-" + marker, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
                )
                try require(other?.text == "other-" + marker, "second author posted a note")
                let mixed: Stories = try await alice.client.query("stories:get_stories")
                try require(mixed.notes.contains { $0.text == other?.text && $0.userID == config.bob.id }, "partner note visible")
            }
            if config.testDevice {
                step = "existing device approval"
                try await existingDeviceApproves(alice, untrusted, marker: marker, jpeg: jpeg)
            }
            step = "recovery"
            // A previous interrupted reset can leave the synthetic account
            // intentionally local-only. This scenario explicitly opts in.
            if try await !bob.coordinator.resolve().state.cloudRecoveryEnabled {
                try await bob.saveCurrentKey()
                print("Fixture enabled the simulated synced Keychain on the approved phone")
            }
            let restored = try Phone(config.bob, config, "restored")
            let phase = try await restored.update()
            try require(phase == .ready, "cloud-simulated restore")
            let history: Stories = try await restored.client.query("stories:get_stories")
            try require(history.notes.contains { $0.text == marker }, "recovered note")
            try require(history.stories.contains { $0.caption == marker }, "recovered caption")
            try await checkPhoto(restored, history: history, marker: marker, author: config.alice.id, jpeg: jpeg)
            print("Separate installation enrolled with simulated synced Keychain and opened both records")
            restored.client.encryption.lock()
            do {
                _ = try restored.client.encryption.requireIdentity()
                throw Failure(check: "key access after lock")
            } catch ContentProtectionError.locked {}
            // Only a synthetic canary is sent to the local inspector.
            print("CANARY=" + marker)
        } catch {
            let reason: String
            if let error = error as? Failure { reason = error.check }
            else if let error = error as? ContentProtectionError { reason = String(describing: error) }
            else if let error = error as? DataExportServiceError { reason = "export " + String(describing: error) }
            else if let error = error as? PaeoniaConvexError { reason = error.logDescription }
            else if let error = error as? URLError { reason = "URL " + String(error.errorCode) }
            else {
                // Keep the stage and error code. Paths, links and server text may contain credentials.
                let failure = error as NSError
                let system = [NSCocoaErrorDomain, NSPOSIXErrorDomain, NSURLErrorDomain]
                let domain = system.contains(failure.domain) ? failure.domain : String(describing: type(of: error))
                reason = "\(domain) \(failure.code)"
            }
            print("Failed \(step) (\(reason))")
            exit(1)
        }
    }

    private static func existingDeviceApproves(_ trusted: Phone, _ fresh: Phone, marker: String, jpeg: Data) async throws {
        guard case .request(_, _, .personal) = try await fresh.update(.request(.personal)),
              let rejected = try await trusted.coordinator.resolve().state.requests.first(where: { $0.scope == .personal })
        else { throw Failure(check: "request to decline") }
        try await trusted.update(.decline(request: rejected.id))
        try require(try await fresh.update() == .recovery(partnerAvailable: true), "decline must not enroll")
        do {
            _ = try fresh.client.encryption.requireIdentity()
            throw Failure(check: "declined installation got keys")
        } catch ContentProtectionError.locked {}
        guard case .request(let code, _, .personal) = try await fresh.update(.request(.personal)) else {
            throw Failure(check: "device code")
        }
        let snapshot = try await trusted.coordinator.resolve()
        guard let request = snapshot.state.requests.first(where: { $0.scope == .personal }) else {
            throw Failure(check: "pending enrollment")
        }
        do {
            _ = try await trusted.update(.approve(request: request.id, code: TransferCode().display))
            throw Failure(check: "incorrect approval accepted")
        } catch ContentProtectionError.unverified {}
        try await trusted.update(.approve(request: request.id, code: code))
        try await fresh.loseCompletion()
        try require(try await fresh.update() == .ready, "approval with no iCloud or second pair check")
        let history: Stories = try await fresh.client.query("stories:get_stories")
        try require(history.notes.contains { $0.text == marker }, "approval history")
        try await checkPhoto(fresh, history: history, marker: marker, author: trusted.client.encryption.requireIdentity().userID, jpeg: jpeg)
        do {
            _ = try await trusted.update(.approve(request: request.id, code: code))
            throw Failure(check: "consumed approval accepted")
        } catch ContentProtectionError.expired {}
        print("Independent device approval survived a lost reply without iCloud. Decline, wrong code and reused approval granted nothing")
    }

    static func pair(_ alice: Phone, _ bob: Phone) async throws {
        let left = try await alice.resolve().state
        let right = try await bob.resolve().state
        if case .verify(let first) = left.phase, case .verify(let second) = right.phase {
            try require(first != second, "directional verification")
            guard let scanner = left.comparison, let display = right.comparison,
                  scanner.safetyCode == display.safetyCode else { throw Failure(check: "shared comparison") }
            if !left.needsOnlyTheirCode && !right.needsOnlyTheirCode {
                try await checkQR(alice, bob, scanner: scanner, display: display)
            } else {
                try await alice.update(.confirmPartner(scanner.compared))
                try await bob.update(.confirmPartner(display.compared))
            }
        }
        if case .awaitingConfirmation = left.phase, case .verify = right.phase {
            guard let scanner = right.comparison, let display = left.comparison,
                  let scan = scanner.scan(display.makeQR()) else { throw Failure(check: "pending comparison") }
            try await bob.update(.confirmPartner(scan))
        }
        try await requireAgreement(alice, bob)
    }

    private static func checkQR(
        _ alice: Phone, _ bob: Phone, scanner: PartnerComparison, display: PartnerComparison
    ) async throws {
        let shown = display.makeQR()
        guard display.scan(shown) == nil, let scan = scanner.scan(shown) else { throw Failure(check: "scan") }
        let waiting = try await alice.resolve(.confirmPartner(scan))
        let receiver = try await bob.resolve()
        guard waiting.state.scannedHere, case .awaitingConfirmation = waiting.state.phase,
              case .verify = receiver.state.phase, waiting.session?.identity.epochID == nil,
              receiver.session?.identity.epochID == nil, let current = receiver.state.comparison,
              current.reply(to: display.makeQR()) == nil, let reply = current.reply(to: shown)
        else { throw Failure(check: "one scan still needs a witness") }
        try await bob.update(.confirmPartner(reply))
        print("Both devices confirmed one in-person QR and the signed reply. Neither could share early")
    }

    static func requireAgreement(_ alice: Phone, _ bob: Phone) async throws {
        try require(try await alice.update() == .ready, "first phone")
        try require(try await bob.update() == .ready, "second phone")
        let one = try alice.client.encryption.requireIdentity()
        let two = try bob.client.encryption.requireIdentity()
        try require(one.coupleID != nil && one.coupleID == two.coupleID, "same active couple")
        try require(one.partnerID == two.userID && two.partnerID == one.userID, "partner binding")
        try require(one.epochID != nil && one.epochID == two.epochID, "accepted epoch")
        print("Independent device certificates and mutually signed relationship verified")
    }

    static func checkPhoto(_ phone: Phone, history: Stories, marker: String, author: UUID, jpeg: Data) async throws {
        guard let found = history.stories.first(where: { $0.caption == marker && $0.accessibilityText == marker }),
              let download = try await phone.client.authorizedMedia(
                for: found.mediaAssetID, use: .attachment(.init(.story, parentID: found.id, authorID: author))
              ) else { throw Failure(check: "restored media reference") }
        let (encrypted, response) = try await URLSession.paeonia.data(from: download.url)
        try require((response as? HTTPURLResponse)?.statusCode == 200, "restored HTTP status")
        try require(try download.open(encrypted) == jpeg, "restored exact photo")
    }

    private static func photo(_ alice: Phone, _ bob: Phone, _ marker: String) async throws -> Data {
        let bytes = NSMutableData()
        guard let context = CGContext(
            data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ), let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure(check: "image source") }
        context.setFillColor(red: 0.3, green: 0.7, blue: 0.25, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        guard let image = context.makeImage() else { throw Failure(check: "make image") }
        CGImageDestinationAddImage(target, image, nil)
        try require(CGImageDestinationFinalize(target), "valid JPEG")
        let original = bytes as Data
        print("SYNTHETIC-JPEG=" + original.base64EncodedString())
        let storyID = UUID()
        let session = try alice.client.encryption.requireIdentity()
        guard let couple = session.coupleID else { throw Failure(check: "missing couple") }
        let device = UUID()
        func op(_ sequence: Int64) -> SyncClientOperation { .init(clientID: device, clientSequence: sequence) }
        let media = MemoryUploadMedia(
            data: original, purpose: .story, mimeType: "image/jpeg", fileExtension: "jpg",
            width: 20, height: 10, accessibilityText: marker, mediaAssetID: UUID()
        )
        let uploaded = try await LiveMemoryMediaUploadService(client: alice.client, isSignedIn: { true }).uploadMedia(
            media, memoryMediaID: storyID, coupleID: couple, reserveOperation: op(1), finalizeOperation: op(2)
        )
        let posted = try await LiveStoriesGateway(client: alice.client).post(
            id: storyID, mediaAssetID: uploaded.mediaAssetID, caption: marker, operation: op(3)
        )
        try require(posted?.caption == marker, "post")
        let feed: Stories = try await bob.client.query("stories:get_stories")
        guard let found = feed.stories.first(where: { $0.id == storyID }),
              let download = try await bob.client.authorizedMedia(
                for: found.mediaAssetID, use: .attachment(.init(.story, parentID: storyID, authorID: session.userID))
              )
        else { throw Failure(check: "media reference") }
        try require(found.caption == marker && found.accessibilityText == marker, "descriptions")
        let (encrypted, response) = try await URLSession.paeonia.data(from: download.url)
        try require((response as? HTTPURLResponse)?.statusCode == 200, "media HTTP status")
        try require(encrypted != original && encrypted.range(of: original) == nil, "storage cipher")
        try require(try download.open(encrypted) == original, "byte-exact photo")
        print("SEALED-PHOTO=" + encrypted.base64EncodedString())
        print("Recipient recovered \(original.count) JPEG bytes from \(encrypted.count) bytes of ciphertext")
        return original
    }
}
