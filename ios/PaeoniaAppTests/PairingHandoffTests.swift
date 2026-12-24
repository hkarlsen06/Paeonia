import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@MainActor
struct PairingHandoffTests {
    private let files = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test(arguments: [true, false], [true, false])
    func bothPhonesKeepTheHeartUntilAccessAndKeysAgree(inviter: Bool, accessFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let pair = try await EncryptionAutomaticInviteTests.Invitation().phones
        let phone = inviter ? pair.alice : pair.bob
        let access = await openInvitation(on: phone)
        let couple = try #require(await pair.server.state.couple)
        let invitation = next(.idle, access)
        var step = invitation
        if !inviter {
            step.acceptedInvite()
            step = next(step, access)
            #expect(step.showsHeart)
            #expect(!access.canOpen(user: phone.user, couple: couple))
        }
        if accessFirst {
            step = next(step, access, expecting: couple)
            #expect(step.showsHeart)
        }
        await access.perform(.refresh)
        step = next(step, access, expecting: accessFirst ? couple : nil)
        guard case .awaitingConfirmation = access.state.phase else { throw RestoreError.unexpected }
        #expect(step.showsHeart)
        #expect(!access.canOpen(user: phone.user, couple: couple))
        let cold = next(.idle, access, expecting: accessFirst ? couple : nil)
        #expect(!cold.showsHeart)
        #expect(cold.showsCelebration == accessFirst)

        _ = try await (inviter ? pair.bob : pair.alice).resolve()
        await access.perform(.refresh)
        try #require(access.canOpen(user: phone.user, couple: couple))
        #expect(access.state.checkedPair?.method == .invitation)
        if !accessFirst {
            step = next(step, access)
            #expect(step.showsHeart)
            // SwiftUI can also coalesce the two directory changes into one frame.
            #expect(next(invitation, access).showsHeart)
        }
        #expect(next(step, access, expecting: couple) == .idle)
    }

    /// The keys can stop being ready before the phone hears back from its own join. The
    /// invitation still fades then, and nothing fades for another account or a lock.
    @Test func theInvitationMayFadeWhenTheKeysChangeBeforeTheReply() async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let phone = try await EncryptionAutomaticInviteTests.Invitation().phones.bob
        let access = await openInvitation(on: phone)
        let invitation = next(.idle, access)
        await access.perform(.refresh)
        #expect(!access.canOpen(user: phone.user, couple: nil))
        let heart = next(invitation, access)
        #expect(invitation.screen == .root && heart.screen == .heart)
        #expect(heart.continues(invitation))
        #expect(!heart.continues(.idle))
        #expect(!heart.continues(.invitation(UUID())))
        access.close()
        #expect(!next(heart, access).continues(heart))
    }

    /// Leaving the heart while it still fades in showed the whole invitation again.
    @Test func quickKeysWaitForTheHeartToArrive() {
        let session = UUID()
        let celebration = RootPairingHandoff.celebrating(session, couple: UUID())
        for wait in [RootPairingHandoff.Wait.access, .partner] {
            let heart = RootPairingHandoff.connecting(session, wait)
            #expect(heart.thenCelebration(.idle, heartIsArriving: true) == heart)
            #expect(heart.thenCelebration(celebration, heartIsArriving: true) == heart)
            #expect(heart.thenCelebration(.idle, heartIsArriving: false) == .idle)
            #expect(heart.thenCelebration(.waiting(session, .access), heartIsArriving: true).showsOptions)
        }
        #expect(RootPairingHandoff.invitation(session).thenCelebration(.idle, heartIsArriving: true) == .idle)
    }

    @Test func aCompletedRetryReturnsToTheInvitationAfterThePartnerLeft() async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let phone = try await EncryptionAutomaticInviteTests.Invitation().phones.bob
        let access = await openInvitation(on: phone)
        let owner = AuthSession.test(id: phone.user.uuidString, profileStatus: .complete)
        let route = RootRoute.access(owner, .unpairedForFlowTest)
        var step = next(.idle, access)
        step.acceptedInvite()
        access.directoryFailed(URLError(.notConnectedToInternet))
        step = next(step, access)
        try #require(step.showsOptions && step.showsHeart)
        let previous = access.lastChecked
        let stale = step.finishIfUnpaired(after: previous, access: access, route: route)
        #expect(!stale)

        var separated = await phone.server.state
        separated.couple = nil
        separated.privateInvite = nil
        await phone.server.rewind(separated)
        await access.perform(.refresh, userInitiated: true)
        let refreshing = RootRoute.resolvingAccess(owner, previous: .unpairedForFlowTest, holding: .unpaired)
        let pending = step.finishIfUnpaired(after: previous, access: access, route: refreshing)
        #expect(!pending)
        let finished = step.finishIfUnpaired(after: previous, access: access, route: route)
        #expect(finished)
        #expect(!next(step, access).showsHeart)
    }

    @Test func aCheckedPairForAnotherCoupleKeepsRetryAvailable() async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let pair = try await EncryptionAutomaticInviteTests.Invitation().phones
        let access = await openInvitation(on: pair.alice)
        let invitation = next(.idle, access)
        _ = try await pair.bob.resolve()
        await access.perform(.refresh)
        let signedCouple = try #require(access.activeIdentity?.coupleID)
        let staleCouple = UUID()
        var step = next(invitation, access, expecting: staleCouple)
        #expect(step.showsHeart)
        access.directoryFailed(URLError(.notConnectedToInternet))
        step = next(step, access, expecting: staleCouple)
        let previous = access.lastChecked
        await access.perform(.refresh, userInitiated: true)
        let owner = AuthSession.test(id: pair.alice.user.uuidString, profileStatus: .complete)
        let route = RootRoute.access(owner, .unpairedForFlowTest)
        let finished = step.finishIfUnpaired(after: previous, access: access, route: route)
        #expect(!finished)
        #expect(next(step, access, expecting: staleCouple).showsOptions)
        #expect(next(step, access, expecting: signedCouple) == .idle)
    }

    @Test func losingTheNetworkDefersHelpUntilContinueAndSigningOutEndsTheHandoff() async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let phone = try await EncryptionAutomaticInviteTests.Invitation().phones.alice
        let access = await openInvitation(on: phone)
        let couple = try #require(await phone.server.state.couple)
        var step = next(.idle, access)
        await access.perform(.refresh)
        access.directoryFailed(URLError(.notConnectedToInternet))
        step = next(step, access, expecting: couple)
        #expect(step.showsCelebration)
        #expect(!access.canOpen(user: phone.user, couple: couple))
        await access.perform(.refresh)
        #expect(next(step, access, expecting: couple) == step)
        #expect(afterContinue(step, access) == .idle)
        #expect(access.state.automaticCheck == .invitation)
        access.close()
        #expect(next(step, access, expecting: couple) == .idle)
    }

    @Test(arguments: [true, false], [true, false])
    func aTypedInviteCelebratesOnlyTheConfirmedRouteBeforeChecking(inviter: Bool, accessFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let pair = try await RestorePair()
        let phone = inviter ? pair.alice : pair.bob
        let access = await openInvitation(on: phone)
        let couple = try #require(await phone.server.state.couple)
        var step = next(.idle, access)
        if !inviter { step.acceptedInvite() }
        if accessFirst {
            step = next(step, access, expecting: couple)
            #expect(step.showsHeart)
            #expect(!step.showsCelebration)
        }
        await access.perform(.refresh)
        guard case .verify = access.state.phase else { throw RestoreError.unexpected }
        let preview = RootPairingHandoff.idle.updated(
            user: phone.user, access: access, atInvitation: false, expectedCouple: nil, previewingPair: true
        )
        #expect(preview.showsHeart && !preview.showsCelebration)
        if !accessFirst {
            step = next(step, access)
            #expect(step.showsHeart)
            #expect(!step.showsCelebration)
        }
        #expect(!next(step, access, expecting: UUID()).showsCelebration)
        step = next(step, access, expecting: couple)
        #expect(step.showsCelebration)
        #expect(next(.idle, access, expecting: couple) == step)
        #expect(!access.canOpen(user: phone.user, couple: couple))
        #expect(step.updated(user: UUID(), access: access, atInvitation: false, expectedCouple: couple) == .idle)
        // The other phone can propose while the heart is still moving.
        let other = inviter ? pair.bob : pair.alice
        let keys = try await other.directory().activePair()
        _ = try await other.resolve(.verify(code: keys.code(from: phone.user)))
        await access.perform(.refresh)
        #expect(next(step, access, expecting: couple) == step)
        #expect(afterContinue(step, access) == .idle)
        #expect(!access.canOpen(user: phone.user, couple: couple))
        guard case .verify = access.state.phase else { throw RestoreError.unexpected }
    }

    @Test(arguments: [true, false])
    func aLateSignatureLeavesTheCelebrationInPlaceUntilContinue(inviter: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let pair = try await EncryptionAutomaticInviteTests.Invitation().phones
        let phone = inviter ? pair.alice : pair.bob
        let access = await openInvitation(on: phone)
        let couple = try #require(await pair.server.state.couple)
        let invite = next(.idle, access)
        await access.perform(.refresh)
        let wait = next(invite, access, expecting: couple)
        guard case let .connecting(session, reason) = wait else { throw RestoreError.unexpected }
        let celebration = next(.waiting(session, reason), access, expecting: couple)
        #expect(celebration.showsCelebration)
        #expect(!access.canOpen(user: phone.user, couple: couple))
        _ = try await (inviter ? pair.bob : pair.alice).resolve()
        await access.perform(.refresh)
        #expect(access.canOpen(user: phone.user, couple: couple))
        #expect(next(celebration, access, expecting: couple) == celebration)
        #expect(afterContinue(celebration, access) == .idle)
    }
}

extension PairingHandoffTests {
    private func afterContinue(_ step: RootPairingHandoff, _ access: EncryptionAccess) -> RootPairingHandoff {
        step.updated(user: access.userID, access: access, atInvitation: false, expectedCouple: nil)
    }

    @Test(arguments: [true, false])
    func theVerifiedOrbitStartsBeforeThePartnerProfileLoads(continuingHeart: Bool) {
        let timeline = PairingCelebrationTimeline(haptics: PairingCelebrationHaptics(
            buildUp: { _ in }, burst: {}, linked: {}, settledWithoutIntro: {}
        ), continuingHeart: continuingHeart, isPartnerPhotoLoading: { true })
        #expect(timeline.showsHeart == continuingHeart)
        #expect(!timeline.showsParticles)
        #expect(!timeline.canSkip)
        var completions = 0
        timeline.begin(playsIntro: true, reduceMotion: false) {
            completions += 1
        }
        // The first frame must show particles without a profile callback.
        #expect(timeline.showsHeart)
        #expect(timeline.showsParticles)
        #expect(timeline.canSkip)
        let playback = timeline.particlePlayback
        #expect(playback.heartOpacity(at: playback.started) == (continuingHeart ? 1.0 : 0.0))
        #expect(playback.opacity(at: playback.started + 1.0 / 60) > 0)
        #expect(!timeline.partnerRevealed)
        #expect(completions == 0)
        timeline.skip()
        #expect(completions == 1)
        #expect(!timeline.showsHeart)
        #expect(timeline.dismissButtonShown)
    }

    @Test func onlyTheVisibleHeartTravelsAndAnOldCompletionCannotEndANewTrip() throws {
        let travel = PairingHeartTravel()
        travel.source = CGRect(x: 180, y: 270, width: 46, height: 46)
        #expect(travel.lift(reduceMotion: false) == nil)
        travel.isVisible = true
        #expect(travel.lift(reduceMotion: true) == nil)
        let first = try #require(travel.lift(reduceMotion: false))
        #expect(travel.lift(reduceMotion: false) == nil)
        travel.cancel()
        let retry = try #require(travel.lift(reduceMotion: false))
        travel.finish(first)
        #expect(travel.trip?.id == retry)

        // A rotation or scroll during the request moves the original heart.
        travel.source = CGRect(x: 390, y: 108, width: 38, height: 38)
        let view = CGRect(x: 48, y: 24, width: 722, height: 340)
        #expect(travel.trip?.start(in: view) == CGPoint(x: 361, y: 103))
        travel.finish(retry)
        #expect(travel.trip == nil)
    }

    @Test(arguments: [true, false])
    func theMovingHeartMeetsTheFirstParticleFrame(landscape: Bool) {
        let field = landscape ? CGRect(x: 191, y: 16, width: 460, height: 178)
                              : CGRect(x: 18, y: 52, width: 354, height: 682)
        let landing = PairingHeartTravel.Landing(field: field)
        let projection = PairingCelebrationParticleProjection(size: field.size)
        let playback = PairingCelebrationParticlePlayback(started: 0, heartIsVisibleAtStart: true)
        let radius = playback.radius(at: 0, closingRadius: projection.closingRadius) * projection.radius
        #expect(landing.center.x == projection.center.x + field.minX)
        #expect(landing.center.y == projection.center.y + field.minY)
        #expect(abs(landing.scale - projection.heartScale(at: radius)) < 0.001)
        #expect((landing.scale < 1) == landscape)
    }

    @Test func theHeartLiftsGentlyAndSlowsIntoTheCelebration() {
        // Sample at 30 fps so a missed display frame can't hide a fast middle.
        let duration = PairingHeartTravel.duration
        let curve = PairingHeartTravel.glide
        let frames = (0...Int(ceil(duration * 30))).map { frame in
            curve.value(at: min(1, Double(frame) / 30 / duration))
        }
        let steps = zip(frames, frames.dropFirst()).map { $1 - $0 }
        #expect(frames[1] < 0.025)
        #expect(steps.allSatisfy { (0...0.09).contains($0) })
        #expect(curve.value(at: 0.5) > 0.65)
        #expect(curve.value(at: 0.8) < 0.99)
        #expect(steps.suffix(8).allSatisfy { $0 < 0.05 })
    }

    private func next(
        _ step: RootPairingHandoff, _ access: EncryptionAccess, expecting couple: UUID? = nil
    ) -> RootPairingHandoff {
        step.updated(user: access.userID, access: access, atInvitation: couple == nil, expectedCouple: couple)
    }

    private func openInvitation(on phone: RestorePhone) async -> EncryptionAccess {
        let linked = await phone.server.state
        var single = linked
        single.couple = nil
        single.privateInvite = nil
        await phone.server.rewind(single)
        let access = EncryptionAccess(
            encryption: .inMemory(), approvals: OfflineApprovalStore(in: files),
            coordinator: EncryptionCoordinator(
                vault: EncryptionVault(user: phone.user, storage: phone.storage), remote: phone
            )
        )
        await access.open(user: phone.user) { nil }
        await phone.server.rewind(linked)
        return access
    }
}
