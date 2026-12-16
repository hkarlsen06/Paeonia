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

    func repeatChannel() throws -> PartnerCheckChannel {
        guard let settled = access.state.checkedPair?.comparison else { throw Failure.stage("settled pair") }
        return settled.guideChannel(settings: true)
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

extension EncryptedReviewJourneyTests {
    /// A repeat check in Settings relays the first phone's choice to the second.
    /// A later pick keeps the first one, and the second phone can clear it.
    func checkRepeatGuide(_ first: Tester, _ second: Tester) async throws {
        let sending = try first.repeatChannel()
        let receiving = try second.repeatChannel()
        guard sending.scope == receiving.scope else { throw Failure.stage("repeat scope") }
        let chosen = try first.client.encryption.guideRequest(sending, method: .listen)
        let sent: PartnerCheckChannel.State = try await first.client.mutation("partnerChecks:choose", args: chosen)
        let args = ["couple_id": receiving.verification.couple.encryptionID, "scope": receiving.scope]
        let seen: PartnerCheckChannel.State = try await second.client.query("partnerChecks:state", args: args)
        guard sent.choice?.id == chosen.id, let choice = seen.choice, choice.id == chosen.id,
              try second.client.encryption.openGuide(receiving, choice: choice) == .read else {
            throw Failure.stage("repeat guide")
        }
        let late = try second.client.encryption.guideRequest(receiving, method: .listen)
        let kept: PartnerCheckChannel.State = try await second.client.mutation("partnerChecks:choose", args: late)
        let dismissal = try second.client.encryption.dismissGuide(receiving, id: choice.id)
        let cleared: PartnerCheckChannel.State = try await second.client.mutation(
            "partnerChecks:clear", args: dismissal
        )
        let left: PartnerCheckChannel.State = try await first.client.query("partnerChecks:state", args: args)
        guard kept.choice?.id == chosen.id, cleared.choice == nil, left.choice == nil else {
            throw Failure.stage("repeat guide kept and cleared")
        }
    }
}
#endif
