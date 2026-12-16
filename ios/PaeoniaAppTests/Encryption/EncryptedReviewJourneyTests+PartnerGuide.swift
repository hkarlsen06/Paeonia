#if DEBUG && targetEnvironment(simulator)
import Foundation
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

extension EncryptedReviewJourneyTests.Tester {
    /// The second person chooses to read the code before switching accounts.
    /// Only the live service carries that choice to the other person.
    func chooseReading() async throws {
        let channel = try comparison().guideChannel(settings: false)
        let command = try client.encryption.guideRequest(channel, method: .read)
        let state: PartnerCheckChannel.State = try await client.mutation("partnerChecks:choose", args: command)
        guard state.choice?.id == command.id, state.choice?.deviceID == command.deviceID,
              state.choice?.sealed == command.sealed else { throw Failure.stage("choose reading") }
        try await requireUnconfirmed()
    }

    func followAndDismiss() async throws {
        let view = try comparison()
        let channel = view.guideChannel(settings: false)
        let args = ["couple_id": channel.verification.couple.encryptionID, "scope": channel.scope]
        let state: PartnerCheckChannel.State = try await client.query("partnerChecks:state", args: args)
        guard let choice = state.choice else { throw Failure.stage("pending guide") }
        let method = try client.encryption.openGuide(channel, choice: choice)
        var journey = PartnerCheckJourney()
        journey.follow(method, comparison: view)
        guard method == .listen, journey.page == .call, journey.reading == false, journey.confirmation == nil else {
            throw Failure.stage("follow listening")
        }
        try await requireUnconfirmed()
        let dismiss = try client.encryption.dismissGuide(channel, id: choice.id)
        let cleared: PartnerCheckChannel.State = try await client.mutation("partnerChecks:clear", args: dismiss)
        let current: PartnerCheckChannel.State = try await client.query("partnerChecks:state", args: args)
        guard cleared.choice == nil, current.choice == nil else { throw Failure.stage("dismiss guide") }
        try await requireUnconfirmed()
    }

    private func requireUnconfirmed() async throws {
        let directory = try await EncryptionGateway(client: client).directory()
        _ = try comparison()
        guard access.state.checkedPair == nil,
              !access.canOpen(user: user, couple: directory.coupleID),
              access.activeIdentity?.epochID == nil, directory.epochs.isEmpty else {
            throw Failure.stage("suggestion approved connection")
        }
    }
}
#endif
