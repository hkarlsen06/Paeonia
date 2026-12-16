#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// Run alone with scripts/encryption-proof/app-live --review. The default
/// alternates two disposable Clerk test identities on a single installation.
/// With --private-invite or --typed-invite each identity gets its own installation.
/// The helper supplies test logins and a subscription, never an encryption key.
@MainActor
struct EncryptedReviewJourneyTests {
    private typealias Failure = SimulatorProofFailure

    @Test(.enabled(if: SimulatorProof.Journey.review.directory != nil))
    func twoPeopleTakeTurnsOnOneInstallation() async throws {
        try await SimulatorProof.run(.review, rehearse)
    }

    /// Run alone with scripts/encryption-proof/hosted-pairing. Two new installations
    /// pair through a typed invitation on the hosted service and relay one repeat-check choice.
    @Test(.enabled(if: SimulatorProof.Journey.hosted.directory != nil))
    func twoInstallationsPairOnTheHostedService() async throws {
        try await SimulatorProof.run(.hosted) { pair in
            guard let marker = pair.marker, marker.count == 24 else { throw Failure.handoff }
            let files = URL.temporaryDirectory.appending(path: UUID().encryptionID)
            defer { try? FileManager.default.removeItem(at: files) }
            try await rehearsePrivate(pair, invitation: .typed, marker: marker, files: files, exchanging: false)
        }
    }

    private func rehearse(_ pair: SimulatorProof) async throws {
        guard let marker = pair.marker, marker.count == 24 else { throw Failure.handoff }
        let files = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        defer { try? FileManager.default.removeItem(at: files) }
        if let invitation = pair.automaticInvite {
            try await rehearsePrivate(pair, invitation: invitation, marker: marker, files: files)
            return
        }
        guard let namespace = URL(string: "https://\(UUID().encryptionID).invalid/") else { throw Failure.handoff }
        let installation = UUID()
        let inbox = try pair.typedHandoff == true ? JourneyStore(UUID(), namespace, installation) : nil
        defer { inbox?.clean() }
        let keys = PaeoniaEncryption.inMemory()
        let approvals = OfflineApprovalStore(in: files)
        func tester(_ login: SimulatorProof.Login, _ label: String) throws -> Tester {
            guard login.local.isEmpty, login.cloud.isEmpty else { throw Failure.handoff }
            return try Tester(
                user: login.id, name: label + marker,
                client: PaeoniaConvexClient(deploymentURL: pair.host, encryption: keys) { login.token },
                store: JourneyStore(login.id, namespace, installation, attempts: inbox), approvals: approvals
            )
        }
        let first = try tester(pair.first, "First ")
        let second = try tester(pair.second, "Second ")
        defer {
            keys.lock()
            second.store.clean()
            first.store.clean()
        }
        let couple = try await confirm(first, second, inbox: inbox)
        try await exchange(first, second, in: couple, marker: marker, files: files)
    }

    func exchange(_ first: Tester, _ second: Tester, in couple: UUID, marker: String, files: URL) async throws {
        let photo = try await second.publish(to: couple, marker: marker, files: files)
        let question = try await second.startDaily(in: couple)
        let initial = try await second.answer(question, files: files)
        try second.leave()
        try await first.resume(couple: couple)
        try await first.read(second, photo: photo, marker: marker, files: files)
        try await first.checkHidden(question, answer: initial)
        let reply = try await first.answer(question, files: files)
        let answers = [initial, reply]
        try await first.checkRevealed(question, answers: answers)
        let chat = try await first.startChat(couple, marker: marker)
        let report = try await EncryptedReportSession.send(
            in: chat.threadID, couple: couple, marker: marker, chat: first.chat, operation: first.next()
        )
        try first.leave()
        try await second.resume(couple: couple)
        try await second.checkRevealed(question, answers: answers)
        try await second.checkChat(chat, author: first.user, marker: marker)
        try await report.check(using: second.client, reporter: second.user, operation: second.next())
        try second.leave()
    }

    private func confirm(_ first: Tester, _ second: Tester, inbox: JourneyStore?) async throws -> UUID {
        try await first.create()
        let invite = try await RemotePairingService(gateway: first.pairing).createInvite(
            operation: first.next(), expiresAt: .now.addingTimeInterval(600)
        )
        let couple: UUID
        if let inbox {
            couple = try await handOffCode(invite, from: first, to: second, inbox: inbox)
        } else {
            try first.leave()
            try await second.create()
            guard let joined = try await second.pairing.acceptInvite(
                inviteCode: invite.code, operation: second.next(), startedOn: nil, restore: false
            ) else { throw Failure.stage("join") }
            couple = joined
            await second.access.perform(.refresh)
        }
        let secondCode = try second.comparison().safetyCode
        try await second.chooseReading()
        try second.leave()
        try await first.signIn()
        try await first.followAndDismiss()
        let firstView = try first.comparison()
        guard firstView.safetyCode == secondCode else { throw Failure.stage("different codes") }
        await first.access.perform(.confirmPartner(firstView.compared))
        guard case .awaitingConfirmation = first.access.state.phase,
              !first.access.canOpen(user: first.user, couple: couple) else { throw Failure.stage("first check") }
        try first.leave()
        try await second.signIn()
        let current = try second.comparison()
        guard current.safetyCode == secondCode else { throw Failure.stage("comparison changed") }
        await second.access.perform(.confirmPartner(current.compared))
        try await second.requirePair(couple)
        return couple
    }

    @MainActor
    final class Tester {
        let user: UUID
        let name: String
        let client: PaeoniaConvexClient
        let store: JourneyStore
        let approvals: OfflineApprovalStore
        let auth: LiveAuthGateway
        let pairing: LivePairingGateway
        let daily: LiveDailyChallengeGateway
        let chat: LiveThreadChatGateway
        private let sequenceID = UUID()
        private var sequence: Int64 = 0
        private var device: UUID?
        private(set) var access: EncryptionAccess

        init(
            user: UUID, name: String, client: PaeoniaConvexClient, store: JourneyStore, approvals: OfflineApprovalStore
        ) {
            self.user = user
            self.name = name
            self.client = client
            self.store = store
            self.approvals = approvals
            auth = LiveAuthGateway(client: client)
            pairing = LivePairingGateway(client: client, isSignedIn: { true })
            daily = LiveDailyChallengeGateway(client: client)
            chat = LiveThreadChatGateway(client: client, isSignedIn: { true })
            access = EncryptionAccess(encryption: client.encryption, approvals: approvals)
        }

        func next() -> SyncClientOperation {
            sequence += 1
            return .init(clientID: sequenceID, clientSequence: sequence)
        }

        func signIn() async throws {
            guard (try? client.encryption.requireIdentity()) == nil else { throw Failure.stage("switch") }
            let launch = try await auth.loadLaunch()
            guard UUID(uuidString: launch.profile.userID) == user, launch.profile.displayName == nil,
                  launch.access.relationshipState?.partnerName.display == nil else { throw Failure.stage("bootstrap") }
            let coordinator = EncryptionCoordinator(
                vault: EncryptionVault(user: user, storage: store), remote: EncryptionGateway(client: client)
            )
            access = EncryptionAccess(encryption: client.encryption, approvals: approvals, coordinator: coordinator)
            await access.open(user: user) { nil }
        }

        func leave() throws {
            access.close()
            try EncryptionInvitationStore(store).sweep(all: true)
            try EncryptionInvitationStore(store.typedInvitationAttempts).sweep(all: true)
            try approvals.invalidate()
            try client.encryption.purge()
            guard (try? client.encryption.requireIdentity()) == nil else { throw Failure.lock }
        }

        func create() async throws {
            try await signIn()
            guard access.state.phase == .setup else { throw Failure.stage("fresh install") }
            await access.perform(.create)
            guard access.canOpen(user: user, couple: nil), let id = access.activeIdentity?.deviceID else {
                throw Failure.stage("setup")
            }
            device = id
            guard try await client.seedProfileNameIfAbsent(name) else { throw Failure.stage("name") }
            let jpeg = EncryptedMediaTests.jpeg
            guard let width = jpeg.width, let height = jpeg.height else { throw Failure.stage("input") }
            let asset = try await auth.uploadProfilePhoto(
                userID: user.encryptionID, compressedImage: .init(
                    data: EncryptedMediaTests.photo(), mediaType: jpeg.mimeType,
                    fileExtension: jpeg.fileExtension, width: width, height: height
                )
            )
            let updated = try await auth.completeProfileOnboarding(
                timeZoneID: "Europe/Oslo", profilePhotoAssetID: asset
            )
            guard updated.displayName == name, updated.profilePhotoAssetID == asset,
                  updated.onboardingCompletedAt != nil else { throw Failure.stage("profile") }
        }

        func comparison() throws -> PartnerComparison {
            guard let comparison = access.state.comparison, !access.canOpen(user: user, couple: nil) else {
                throw Failure.stage("compare")
            }
            if case .verify = access.state.phase { return comparison }
            guard access.state.waitingForTypedReply else { throw Failure.stage("manual fallback") }
            return comparison
        }

        func resume(couple: UUID) async throws {
            try await signIn()
            try await requirePair(couple)
        }

        func requirePair(_ couple: UUID) async throws {
            guard access.canOpen(user: user, couple: couple), access.activeIdentity?.deviceID == device,
                  access.state.checkedPair != nil, access.state.devices.count == 1,
                  access.state.devices.first?.current == true else { throw Failure.stage("paired device") }
            try await client.shareProfileNameIfNeeded()
            try await client.rewrapPrePairMedia()
        }
    }
}

fileprivate extension EncryptedReviewJourneyTests.Tester {
    typealias Tester = EncryptedReviewJourneyTests.Tester
    private typealias Failure = SimulatorProofFailure

    func publish(to couple: UUID, marker: String, files: URL) async throws -> StoriesLivePhoto {
        let stories = LiveStoriesGateway(client: client)
        let note = try await stories.submitNote(marker, owner: user, couple: couple, operation: next())
        guard note?.text == marker else { throw Failure.stage("own note") }
        let photo = try StoriesLivePhoto(author: client.encryption.requireOnlineIdentity(), caption: marker)
        try await photo.send(using: stories, at: files.appending(path: "upload"))
        return photo
    }

    func read(_ other: Tester, photo: StoriesLivePhoto, marker: String, files: URL) async throws {
        let profile = try await auth.loadLaunch()
        guard let relation = profile.access.relationshipState, relation.partnerUserID == other.user,
              relation.partnerName.display == other.name, let avatar = relation.partnerProfilePhotoAssetID else {
            throw Failure.stage("partner name and photo")
        }
        let cache = FileProfilePhotoImageCache(
            directoryURL: files.appending(path: "avatar"), encryption: client.encryption
        )
        let avatars = ProfilePhotoImageService(cache: cache, urlProvider: ProfilePhotoURLService(client: client))
        let original = try EncryptedMediaTests.photo()
        guard await avatars.profilePhotoData(for: avatar, ownerID: other.user) == original else {
            throw Failure.stage("partner avatar")
        }
        let feed: RemoteStories = try await client.query("stories:get_stories")
        guard feed.notes.contains(where: { $0.text == marker && $0.userID == other.user }),
              let story = feed.stories.first(where: { $0.story.id == photo.id })?.story,
              story.authorUserID == other.user, story.caption == marker else { throw Failure.stage("story") }
        let images = MemoryMediaImageService(client: client, directoryURL: files.appending(path: "image"))
        guard await images.imageData(for: story.mediaAssetID, context: story.mediaContext) == original else {
            throw Failure.stage("story photo")
        }
        try await EncryptedSearchSession.check(story: story, encryption: client.encryption, files: files)
    }

    func startDaily(in couple: UUID) async throws -> DailyQuestionRow {
        let snapshot = try await daily.startDailyChallenge(operation: next())
        guard let question = snapshot.questions.first(where: { $0.coupleID == couple && $0.isCurrentDay }) else {
            throw Failure.stage("daily")
        }
        return question
    }

    struct Answer {
        let id: UUID
        let author: UUID
        let payload: DailyAnswerPayload
        let media: DailyMedia?
    }

    func answer(_ question: DailyQuestionRow, files: URL) async throws -> Answer {
        let id = UUID()
        var payload = DailyAnswerPayload(destination: .init(ownerID: user, coupleID: question.coupleID))
        var media: DailyMedia?
        for kind in question.answerKinds {
            switch kind {
            case .text: payload.text = name
            case .partnerChoice: payload.partnerChoiceUserID = user
            case .eitherOr: payload.optionChoice = .first
            case .photo, .voice:
                let attachment = try await uploadDailyMedia(
                    photo: kind == .photo, answer: id, couple: question.coupleID, files: files
                )
                payload.mediaAssetIDs = [attachment.id]
                payload.mediaAccessibilityText = "Description " + name
                media = attachment
            case .unknown: throw Failure.stage("daily prompt")
            }
        }
        let result = try await daily.submitAnswer(
            instanceID: question.instanceID, answerID: id, payload: payload, operation: next()
        )
        guard result == id else { throw Failure.stage("answer") }
        return Answer(id: id, author: user, payload: payload, media: media)
    }

    private func uploadDailyMedia(photo: Bool, answer: UUID, couple: UUID, files: URL) async throws -> DailyMedia {
        let bytes = try photo ? EncryptedMediaTests.photo() : EncryptedMediaCacheTests.voice()
        let metadata = photo ? EncryptedMediaTests.jpeg :
            EncryptedMediaMetadata(mimeType: "audio/mp4", fileExtension: "m4a", durationMs: 500)
        let context = MediaReadContext(photo ? .daily : .voice, parentID: answer, authorID: user)
        let upload = MediaUpload(
            parentKind: "daily_answer_media", parentID: answer, purpose: context.purpose.rawValue,
            mediaType: context.mediaType, mimeType: metadata.mimeType, fileExtension: metadata.fileExtension,
            coupleID: couple, width: metadata.width, height: metadata.height, durationMs: metadata.durationMs
        )
        let store = EncryptedMediaUploadStore(directory: files.appending(path: answer.encryptionID))
        let id = try await MediaUploader(client: client, store: store).upload(
            bytes, as: upload, reserveOperation: next(), finalizeOperation: next()
        )
        try await store.removeAll()
        let media = DailyMedia(id: id, use: .attachment(context), metadata: metadata, bytes: bytes)
        // Even the author cannot fetch a finalized upload until an answer links it.
        try await media.checkHidden(using: client)
        return media
    }

    func checkHidden(_ question: DailyQuestionRow, answer: Answer) async throws {
        let snapshot = try await daily.loadTodaySnapshot()
        let item = snapshot.questions.first { $0.instanceID == question.instanceID }
        guard item?.partnerAnswerID == answer.id, item?.canViewPartnerAnswer == false else {
            throw Failure.stage("first answer")
        }
        let rows = snapshot.answerDetails.filter { $0.instanceID == question.instanceID }
        guard rows.count == 1, let row = rows.first, row.answerUserID == answer.author, row.answerID == answer.id,
              !row.canViewAnswer, row.textBody == nil, row.selectedUserID == nil, row.selectedOption == nil,
              row.mediaAssetIDs.isEmpty, row.mediaAccessibilityText == nil else {
            throw Failure.stage("early answer")
        }
        // The partner still cannot get a signed URL even with the exact asset ID.
        try await answer.media?.checkHidden(using: client)
    }

    func checkRevealed(_ question: DailyQuestionRow, answers: [Answer]) async throws {
        let snapshot = try await daily.loadTodaySnapshot()
        let rows = snapshot.answerDetails.filter { $0.instanceID == question.instanceID }
        guard rows.count == 2 else { throw Failure.stage("reveal count") }
        for answer in answers {
            let expected = answer.payload
            guard let item = rows.first(where: { $0.answerUserID == answer.author }), item.answerID == answer.id,
                  item.canViewAnswer, item.unreadable != true, item.textBody == expected.text,
                  item.selectedOption == expected.optionChoice,
                  item.mediaAssetIDs == expected.mediaAssetIDs,
                  item.mediaAccessibilityText == expected.mediaAccessibilityText,
                  item.selectedUserID == expected.partnerChoiceUserID else {
                throw Failure.stage("daily reveal")
            }
            try await answer.media?.checkDownload(using: client)
        }
    }

    struct DailyMedia {
        let id: UUID
        let use: MediaDownloadUse
        let metadata: EncryptedMediaMetadata
        let bytes: Data

        func checkHidden(using client: PaeoniaConvexClient) async throws {
            do {
                _ = try await client.authorizedMedia(for: id, use: use)
                throw Failure.stage("early daily media")
            } catch PaeoniaConvexError.server(
                code: PaeoniaConvexError.accessDeniedCode?, message: "media asset is not available"
            ) {
                return
            }
        }

        func checkDownload(using client: PaeoniaConvexClient) async throws {
            guard let link = try await client.authorizedMedia(for: id, use: use),
                  link.url.scheme == "http", let host = link.url.host(), ["127.0.0.1", "localhost"].contains(host),
                  link.url.path() == "/media",
                  try EncryptedMedia.metadata(reference: link.reference, encryption: client.encryption) == metadata,
                  try await link.download() == bytes else { throw Failure.stage("daily media download") }
        }
    }

    func startChat(_ couple: UUID, marker: String) async throws -> ThreadChatMessageResponse {
        try await chat.createThreadWithMessage(
            .init(subject: .couple, coupleID: couple, body: marker), mediaAssetIDs: [], operation: next()
        )
    }

    func checkChat(_ sent: ThreadChatMessageResponse, author: UUID, marker: String) async throws {
        let page = try await chat.loadMessages(
            threadID: sent.threadID, subjectID: ThreadChatSubject.coupleChatID, before: nil
        )
        let message = page.messages.first { $0.id == sent.messageID }
        guard message?.senderUserID == author, message?.body == marker else { throw Failure.stage("chat") }
    }
}
#endif
