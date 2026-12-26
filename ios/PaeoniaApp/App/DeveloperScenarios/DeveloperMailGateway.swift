#if DEBUG
import Foundation

/// Sends, changes, opens and deletes letters in memory. A letter for now arrives at once, and one
/// for later or for the next meeting stays sealed. Without delivery options their read fails.
actor DeveloperMailGateway: MailGateway {
    private var letters: [UUID: Letter]
    private let options: MailDeliveryOptions?
    private var losesNextSend: Bool

    init(letters: [Letter], deliveryOptions: MailDeliveryOptions?, losesFirstSend: Bool = false) {
        self.letters = Dictionary(uniqueKeysWithValues: letters.map { ($0.id, $0) })
        options = deliveryOptions
        losesNextSend = losesFirstSend
    }

    // Protocol methods replace the network boundary with local results.
    // swiftlint:disable async_without_await
    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        if losesNextSend {
            losesNextSend = false
            throw URLError(.notConnectedToInternet)
        }
        return store(letter, photo: photo, createdAt: .now)
    }

    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        guard let old = letters[letter.id] else {
            throw PaeoniaConvexError.server(code: "P0002", message: "letter was deleted")
        }
        guard old.state == .sealed else {
            throw PaeoniaConvexError.server(code: "40001", message: "letter already arrived")
        }
        return store(letter, photo: photo, createdAt: old.createdAt ?? .now)
    }

    private func store(_ letter: LetterSend, photo: MemoryUploadMedia?, createdAt: Date) -> Letter {
        let now = Date()
        let deliverAt: Date? = switch letter.content.delivery {
        case .now: now
        case .morning:
            LetterDelivery.nextMorning(
                after: now, in: TimeZone(identifier: options?.partnerTimeZoneID ?? "UTC") ?? .current
            )
        case let .at(date): date
        case .together, .openWhen: nil
        }
        let arrived = deliverAt.map { $0 <= now } ?? false
        let stored = Letter(
            id: letter.id, authorUserID: DeveloperScenarioFixture.currentUserID,
            recipientUserID: DeveloperScenarioFixture.partnerUserID, templateKey: letter.content.templateKey,
            body: letter.content.trimmedBody,
            mediaAssetID: photo == nil ? letter.content.storedPhotoID : DeveloperMailFixture.photo,
            deliveryKind: letter.content.delivery.kind, deliverAt: deliverAt,
            state: arrived ? .delivered : .sealed, deliveredAt: arrived ? now : nil,
            openedAt: nil, createdAt: createdAt, occasion: letter.content.delivery.occasion
        )
        letters[stored.id] = stored
        return stored
    }

    func open(id: UUID) async throws -> Letter {
        guard let sealed = letters[id] else { throw URLError(.fileDoesNotExist) }
        let letter = sealed.opened(at: sealed.openedAt ?? .now)
        letters[id] = letter
        return letter
    }

    func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {
        letters[id] = nil
    }

    func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage {
        MailPage()
    }

    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions {
        guard let options else { throw URLError(.badServerResponse) }
        return options
    }
    // swiftlint:enable async_without_await
}
#endif
