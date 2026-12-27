import Foundation

/// Sends this phone's `LocationDeviceState` to the server, one report at a
/// time. A state the server already confirmed in this launch is not sent
/// again, and a failed report is sent at the next `report()`.
final class LocationDeviceStateReporter {
    /// The state to send now, or `nil` when nothing should be sent.
    var currentState: @MainActor () -> LocationDeviceState? = { nil }
    /// Gets the state that was sent and the server's answer. Returns the
    /// state the server now holds, or `nil` to send again next time.
    var handleAnswer: @MainActor (LocationDeviceState, ReportLocationDeviceStateResponse) -> LocationDeviceState? = {
        state, _ in state
    }

    typealias Send = @MainActor (LocationDeviceState, Date) async throws -> ReportLocationDeviceStateResponse
    private var send: Send?
    private var task: Task<Void, Never>?
    private var reportsAgain = false
    private var lastConfirmed: LocationDeviceState?

    init(send: Send? = nil) {
        self.send = send
    }

    func report() {
        guard task == nil else {
            reportsAgain = true
            return
        }
        guard let state = currentState(), state != lastConfirmed, let send = makeSender() else {
            return
        }
        task = Task {
            guard !Task.isCancelled else { return }
            let answer = try? await send(state, Date())
            // A reply to the same account and couple can predate a key reset.
            guard !Task.isCancelled else { return }
            if let answer { lastConfirmed = handleAnswer(state, answer) }
            task = nil
            if reportsAgain {
                reportsAgain = false
                report()
            }
        }
    }

    /// Called when local data is cleared, so the next sign-in reports again.
    func forget() {
        task?.cancel()
        task = nil
        reportsAgain = false
        lastConfirmed = nil
    }

    private func makeSender() -> Send? {
        if let send { return send }
        guard let client = try? PaeoniaConvexClientProvider.shared.client() else { return nil }
        let gateway = LiveLocationGateway(client: client)
        let made: Send = { try await gateway.reportDeviceState($0, reportedAt: $1) }
        send = made
        return made
    }
}
