import Foundation
@preconcurrency import LiveCommunicationKit
import SwiftUI
import Testing
@testable import PaeoniaApp

/// One phone in a voice call that both of them are muted in.
@MainActor
final class CallQuietPhone {
    let system = CallQuietService()
    let engine: CallEngine
    let center: CallCenter
    let run: CallRun

    init(isMuted: Bool = true) {
        engine = CallEngine(system: system)
        center = CallCenter(engine: engine)
        engine.center = center
        engine.quietOfferDelay = .seconds(0.3)
        system.engine = engine
        let (callID, deviceID) = (UUID(), UUID())
        var machine = CallMachine.outgoing(callID: callID, deviceID: deviceID, ringDeadline: .now + 50).0
        _ = machine.reduce(
            .registered(StartedCall(callID: callID, outcome: .ringing, devicesVersion: 1)), now: .now)
        _ = machine.reduce(.audioActivated, now: .now)
        _ = machine.reduce(.connected, now: .now)
        run = CallRun(machine: machine, conversationID: callID)
        // A test has no server to tell that this phone is still in the call.
        run.heartbeat = Task {}
        engine.run = run
        center.session = CallSession(
            id: callID, direction: .outgoing, phase: machine.phase, isMuted: isMuted, isPartnerMuted: true,
            audioRoute: .speaker)
    }

    var session: CallSession {
        get { center.session ?? CallSession(id: UUID(), direction: .outgoing, phase: .ended(.hungUp)) }
        set { center.session = newValue }
    }

    func wait(at location: SourceLocation = #_sourceLocation, until isTrue: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !isTrue(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(isTrue(), sourceLocation: location)
    }
}

/// The phone's call service, which hands a mute back to the engine as the real one does.
@MainActor
final class CallQuietService: CallSystem {
    weak var engine: CallEngine?
    var asks: [Bool] = []

    func requestMute(_ conversationID: UUID, isMuted: Bool) {
        asks.append(isMuted)
        carryOut(conversationID, isMuted: isMuted)
    }

    /// AirPods, the Lock Screen or the car, which the engine hears from the system alone.
    func turnsMicrophone(on isOn: Bool) {
        guard let run = engine?.run else { return }
        carryOut(run.conversationID, isMuted: !isOn)
    }

    private func carryOut(_ conversationID: UUID, isMuted: Bool) {
        engine?.handle(CallSystemRequest(
            action: .mute(isMuted), conversationID: conversationID, fulfill: {}, fail: {}))
    }

    func start(delegate _: any CallSystemDelegate) {}
    func startOutgoing(_: UUID, to _: Handle, isVideo _: Bool) {}
    func reportIncoming(_: UUID, from _: Handle, isVideo _: Bool) {}
    func reportConnecting(_: UUID) {}
    func reportConnected(_: UUID, at _: Date) {}
    func reportUpdated(_: UUID, hasVideo _: Bool) {}
    func reportRenamed(_: UUID, to _: Handle) {}
    func reportEnded(_: UUID, reason _: CallEndReason) {}
    func requestJoin(_: UUID) {}
    func requestEnd(_: UUID) {}
}
