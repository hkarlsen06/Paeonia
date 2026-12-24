import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@MainActor
struct PartnerCheckGuideTests {
    private typealias Channel = PartnerCheckChannel

    @Test(arguments: PartnerCheckChoice.allCases)
    func oneChoiceGuidesBothScreensWithoutAcceptingThePair(_ method: PartnerCheckChoice) async throws {
        let phones = try await RestorePair()
        let source = try await phones.alice.resolve()
        let destination = try await phones.bob.resolve()
        let sender = try #require(source.session)
        let recipient = try #require(destination.session)
        let alice = try #require(source.state.comparison).guideChannel(settings: false)
        let bob = try #require(destination.state.comparison).guideChannel(settings: false)
        let encryption = PaeoniaEncryption.inMemory()
        encryption.install(recipient)
        let transport = RecordingLiveTransport()
        let feed = LiveQueryService(transport: transport, encryption: encryption, reconnects: nil)
        let writes = LockedBox<[Channel.Command]>([])
        let guide = PartnerCheckGuide(encryption: encryption, feed: feed) { command in
            writes.mutate { $0.append(command) }
        }
        let watch = Task { await guide.watch(bob) }
        defer { watch.cancel() }
        try #require(await waitUntil { transport.subscriptionCount == 1 })
        #expect(transport.paths.value == ["partnerChecks:state"])
        #expect(transport.args.value.first?["scope"] == "\"\(bob.scope)\"")
        let original = try alice.command(for: method, session: sender)
        let page = Channel.State(choice: original.choice)
        try transport.send(page)
        try #require(await waitUntil { await guide.suggestion?.id == original.id })
        #expect(guide.suggestion?.method == method.complement)
        #expect(guide.suggestion?.channel == bob)
        #expect(writes.value.isEmpty)
        guide.dismiss()
        try transport.send(page)
        let next = try alice.command(for: method, session: sender)
        try transport.send(Channel.State(choice: next.choice))
        try #require(await waitUntil { await guide.suggestion?.id == next.id })
        let old = try #require(original.choice)
        guide.receive(old, on: bob)
        #expect(guide.suggestion?.id == next.id)
        guide.choose(.read, on: bob)
        try await checkWrites(writes, clearing: original.id, then: next.id, alice: alice, sender: sender)
        #expect(guide.suggestion == nil)
        #expect(try encryption.requireOnlineIdentity().epochID == nil)
        #expect(await phones.server.state.epochs.isEmpty)
    }

    private func checkWrites(
        _ writes: LockedBox<[Channel.Command]>, clearing original: UUID, then next: UUID,
        alice: Channel, sender: EncryptionSession
    ) async throws {
        try #require(await waitUntil { writes.value.count == 3 })
        let issued = writes.value
        #expect(issued[0].id == original && issued[0].sealed == nil)
        #expect(issued[1].id == next && issued[1].sealed == nil)
        let response = try #require(issued[2].choice)
        #expect(try alice.received(response, session: sender) == .listen)
    }

    /// In Settings both people can tap Compare on a call before either update
    /// arrives, or one can tap just as the other's choice lands. Only one reads.
    @Test(arguments: [false, true])
    func simultaneousCallChoicesInSettingsLeaveOneReader(bobSawAliceFirst: Bool) async throws {
        let phones = try await RestorePair()
        let sessions = try await phones.confirm()
        let service = ChoiceService()
        var alice = try await CallScreen(phones.alice, sessions.alice, service)
        var bob = try await CallScreen(phones.bob, sessions.bob, service)
        alice.tapCompareOnCall()
        if bobSawAliceFirst {
            try #require(await waitUntil { service.shown.value.count == 1 })
            // The update is in, but the screen has not followed it yet.
            bob.guide.receive(try #require(service.shown.value[0]), on: bob.channel)
        }
        bob.tapCompareOnCall()
        try #require(await waitUntil { service.shown.value.count == (bobSawAliceFirst ? 3 : 2) })
        // Each phone sees every update, in order.
        for choice in service.shown.value.compactMap({ $0 }) {
            alice.follow(choice)
            bob.follow(choice)
        }
        #expect(alice.journey.page == .call)
        #expect(bob.journey.page == .call)
        #expect([alice.reads, bob.reads].filter { $0 }.count == 1)
    }

    @Test func lockingThenReopeningTheSameKeysDropsTheOldScreensUpdates() async throws {
        let phones = try await RestorePair()
        let first = try await phones.alice.resolve()
        let second = try await phones.bob.resolve()
        let sender = try #require(first.session)
        let recipient = try #require(second.session)
        let alice = try #require(first.state.comparison).guideChannel(settings: false)
        let bob = try #require(second.state.comparison).guideChannel(settings: false)
        let device = PaeoniaEncryption.inMemory()
        device.install(recipient)
        let transport = RecordingLiveTransport()
        let feed = LiveQueryService(transport: transport, encryption: device, reconnects: nil)
        let guide = PartnerCheckGuide(encryption: device, feed: feed) { _ in Issue.record("Unexpected write") }
        let finished = LockedBox(false)
        let watch = Task {
            await guide.watch(bob)
            finished.mutate { $0 = true }
        }
        defer { watch.cancel() }
        try #require(await waitUntil { transport.subscriptionCount == 1 })
        device.lock()
        device.install(recipient)
        let pending = try alice.command(for: .listen, session: sender)
        try transport.send(Channel.State(choice: pending.choice))
        #expect(await waitUntil { finished.value })
        #expect(guide.suggestion == nil)
    }
}

/// Keeps the first active choice and lets either phone clear it, as `partnerChecks` does.
private final class ChoiceService: Sendable {
    /// The choice a subscriber sees after each write.
    let shown = LockedBox<[PartnerCheckChannel.Choice?]>([])

    func apply(_ command: PartnerCheckChannel.Command) {
        shown.mutate { history in
            var active = history.last.flatMap { $0 }
            if let choice = command.choice {
                if active == nil { active = choice }
            } else if active?.id == command.id {
                active = nil
            }
            history.append(active)
        }
    }
}

/// What `PartnerCheckFlow` does with a tap on Compare on a call and with a partner's choice in Settings.
@MainActor
private struct CallScreen {
    let guide: PartnerCheckGuide
    let channel: PartnerCheckChannel
    private let comparison: PartnerComparison
    private(set) var journey = PartnerCheckJourney()

    var reads: Bool { journey.reads(as: .settings, hasProposal: false, comparison: comparison) }

    init(_ phone: RestorePhone, _ session: EncryptionSession, _ service: ChoiceService) async throws {
        comparison = try #require(try await phone.resolve().state.checkedPair?.comparison)
        channel = comparison.guideChannel(settings: true)
        let encryption = PaeoniaEncryption.inMemory()
        encryption.install(session)
        let feed = LiveQueryService(transport: RecordingLiveTransport(), encryption: encryption, reconnects: nil)
        guide = PartnerCheckGuide(encryption: encryption, feed: feed) { service.apply($0) }
    }

    mutating func tapCompareOnCall() {
        guide.choose(journey.call(as: .settings, hasProposal: false, comparison: comparison), on: channel)
    }

    mutating func follow(_ choice: PartnerCheckChannel.Choice) {
        let previous = guide.suggestion
        guide.receive(choice, on: channel)
        if let suggestion = guide.suggestion, suggestion != previous {
            journey.follow(suggestion.method, comparison: comparison)
        }
    }
}
