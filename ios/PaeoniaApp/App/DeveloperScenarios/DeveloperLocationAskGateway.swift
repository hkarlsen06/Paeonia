#if DEBUG
  import Foundation

  /// Lets this person ask, and takes a second to do it.
  nonisolated struct DeveloperLocationAskGateway: LocationAskGateway {
    func readings() -> AsyncStream<LocationAskReading> {
      AsyncStream { $0.yield(LocationAskReading(canAsk: true, isOpen: false, nextAskAt: nil)) }
    }

    func ask(messageID _: UUID) async throws {
      try await Task.sleep(for: .seconds(1))
    }

    func decline(messageID _: UUID) throws {}
  }
#endif
