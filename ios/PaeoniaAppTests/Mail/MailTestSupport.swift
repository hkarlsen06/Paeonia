import Foundation
@testable import PaeoniaApp

/// A mail server that does nothing. Each fake adds the calls its tests need.
nonisolated protocol TestMailGateway: MailGateway {}

// The protocol's calls go to a server, so they are async even though these answer at once.
// swiftlint:disable async_without_await
nonisolated extension TestMailGateway {
    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? { nil }
    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? { nil }
    func open(id: UUID) async throws -> Letter { throw URLError(.badServerResponse) }
    func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {}
    func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage { MailPage() }
    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions { MailDeliveryOptions() }
}
// swiftlint:enable async_without_await
