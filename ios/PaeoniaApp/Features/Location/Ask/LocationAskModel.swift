import SwiftUI

/// "Ask for location" on the Us tab, followed only while the partner has sharing off (`PairedHomeView`).
@MainActor
@Observable
final class LocationAskModel {
    /// What the notice about the partner's missing location offers.
    nonisolated enum Offer: Equatable, Sendable {
        case ask
        case sending
        case asked
    }

    private var reading: LocationAskReading?
    private var coupleID: UUID?
    private var isSending = false

    /// Nil when there is nothing to offer: the partner's app is too old, or the last ask was too recent.
    var offer: Offer? {
        guard let reading else { return nil }
        if reading.isOpen { return .asked }
        guard reading.canAsk, reading.nextAskAt.map({ $0 <= .now }) ?? true else { return nil }
        return isSending ? .sending : .ask
    }

    func run(_ gateway: any LocationAskGateway, coupleID: UUID?) async {
        if self.coupleID != coupleID { reading = nil }
        self.coupleID = coupleID
        for await next in gateway.readings() {
            guard !Task.isCancelled else { return }
            reading = next
        }
    }

    func ask(_ gateway: any LocationAskGateway) async throws {
        guard offer == .ask else { return }
        isSending = true
        defer { isSending = false }
        try await gateway.ask(messageID: UUID())
        reading?.isOpen = true
    }
}
