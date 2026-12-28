import Foundation
@preconcurrency import LiveKitWebRTC
import Testing
@testable import PaeoniaApp

/// Someone pauses their location during a call, with a relay that never answers.
@Suite(.serialized)
@MainActor
struct CallHideAddressTests {
    @Test func aPhoneThatPausesWhileItRingsAnswersTheOfferItHas() async throws {
        let call = try await LoopbackCall()
        defer { call.close() }
        try await callWaitFor("the caller's offer") { call.callee.peerConnection.remoteDescription != nil }
        let direct = call.callee.peerConnection

        let hiding = Task { await call.callee.hideAddress { call.silentRelay } }
        await Task.yield()
        call.callee.answer()
        // The caller has the answer long before it would send another offer, which it does after two seconds.
        try await callWaitFor("the answer", within: .seconds(1.5)) {
            call.caller.peerConnection.signalingState == .stable && call.caller.peerConnection.remoteDescription != nil
        }
        #expect(call.callee.peerConnection !== direct)
        #expect(call.callee.peerConnection.configuration.iceTransportPolicy == .relay)
        #expect(!call.caller.isConnected)
        #expect(await hiding.value)
        #expect(call.callee.isRelaySilent)
    }

    @Test func aPhoneWithoutARelayTakesNoOtherNetworkWhileItAsksForOne() async throws {
        let call = try await LoopbackCall(hasRelay: false)
        defer { call.close() }
        let direct = call.caller.peerConnection
        _ = await call.caller.hideAddress {
            #expect(direct.configuration.iceTransportPolicy == .relay)
            return call.silentRelay
        }
    }

    @Test func aCallThatRunsKeepsItsPathWithoutARelayAndTriesAgain() async throws {
        let call = try await LoopbackCall()
        defer { call.close() }
        call.callee.answer()
        try await callWaitFor("the call to connect") { call.caller.isConnected && call.callee.isConnected }
        let direct = call.caller.peerConnection

        for _ in 0..<2 {
            #expect(await !call.caller.hideAddress { call.silentRelay })
            #expect(call.caller.peerConnection === direct && call.caller.isConnected)
            #expect(direct.configuration.iceTransportPolicy == .relay)
        }
    }

    @Test func sharingAgainGivesACallThatStayedDirectItsOtherPathsBack() async throws {
        let call = try await LoopbackCall()
        defer { call.close() }
        call.callee.answer()
        try await callWaitFor("the call to connect") { call.caller.isConnected && call.callee.isConnected }
        let direct = call.caller.peerConnection
        #expect(await !call.caller.hideAddress { call.silentRelay })

        call.caller.stopHidingAddress()
        #expect(direct.configuration.iceTransportPolicy == .all && !call.caller.servers.relayOnly)
        #expect(call.caller.peerConnection === direct && call.caller.isConnected)
        // The next pause hides it again.
        #expect(await !call.caller.hideAddress { call.silentRelay })
        #expect(direct.configuration.iceTransportPolicy == .relay && call.caller.servers.relayOnly)
    }

    @Test func aCallThatMovedWithoutARelayAsksForOneAgain() async throws {
        let call = try await LoopbackCall(hasRelay: false)
        defer { call.close() }
        let direct = call.caller.peerConnection
        var asked = 0
        _ = await call.caller.hideAddress { asked += 1; return call.silentRelay }
        try await callWaitFor("the move") { call.caller.peerConnection !== direct }
        _ = await call.caller.hideAddress { asked += 1; return call.silentRelay }
        #expect(asked == 2)
        // Sharing again never opens a connection that was made to hide the address.
        call.caller.stopHidingAddress()
        #expect(call.caller.peerConnection.configuration.iceTransportPolicy == .relay && call.caller.servers.relayOnly)
    }

    @Test func onlySharingAgainShowsTheAddress() {
        let pause = Date(timeIntervalSince1970: 60)
        func sharing(isOn: Bool, until: Date?, at now: TimeInterval) -> CallOwnSharing {
            let me = UUID()
            let row = LocationVisibilitySnapshot(
                ownerUserID: me, coupleID: UUID(), viewerUserID: me, partnerUserID: nil, visibilityState: .viewerPaused,
                viewerSharingEnabled: isOn, partnerSharingEnabled: false, partnerLocation: nil,
                partnerLocationIsStale: false, updatedAt: .distantPast, refreshedAt: .distantPast,
                viewerPausedUntil: until
            )
            return CallOwnSharing(row, at: Date(timeIntervalSince1970: now))
        }
        #expect(sharing(isOn: true, until: pause, at: 59) == .paused(until: pause))
        #expect(sharing(isOn: true, until: pause, at: 60) == .on)
        #expect(sharing(isOn: true, until: nil, at: 59) == .on)
        #expect(sharing(isOn: false, until: nil, at: 59) == .unknown)
        #expect(sharing(isOn: false, until: pause, at: 59) == .unknown)
    }
}

/// Two phones' call sessions, connected through the loopback relay room.
@MainActor
private final class LoopbackCall {
    let caller: CallMediaSession
    let callee: CallMediaSession
    private let room: CallLoopbackRoom
    /// Nothing listens there.
    let silentRelay: CallIceServers

    init(hasRelay: Bool = true) async throws {
        let turn = #"{"urls": "turn:127.0.0.1:9?transport=udp", "username": "one", "credential": "two"}"#
        let silentRelay = try JSONDecoder().decode(CallIceServers.self, from: Data("""
            {"ice_servers": [\(hasRelay ? turn : "")], "relay_only": false}
            """.utf8))
        self.silentRelay = silentRelay
        let room = try CallLoopbackRoom()
        self.room = room
        try await callWaitFor("loopback WebSocket listener") { room.ticket != nil }
        let ticket = try #require(room.ticket)
        let keys = try EncryptionFixture.makePair()
        let id = UUID()
        func session(_ role: CallMediaSession.Role, _ encryption: PaeoniaEncryption) throws -> CallMediaSession {
            try CallMediaSession(
                callID: id, devicesVersion: 1, role: role, servers: silentRelay, backend: CallBackend(),
                initialTicket: ticket, partnerCameraFeeds: CallByLane { _ in CallVideoFeed() },
                localCameraFeeds: CallByLane { _ in CallVideoFeed() }, partnerScreenFeed: CallVideoFeed(),
                isMuted: true, camera: CallCameraChoice(), heat: .normal, camerasShown: .small, encryption: encryption
            )
        }
        caller = try session(.offerer, keys.alice)
        callee = try session(.answerer, keys.bob)
        // The room takes the first phone for the caller's.
        caller.start()
        try await callWaitFor("the caller in the room") { room.connectedDevices == 1 }
        callee.start()
    }

    func close() {
        caller.close()
        callee.close()
        room.close()
    }
}

@MainActor
private func callWaitFor(_ step: String, within limit: Duration = .seconds(8), _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !ready() {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step)")
        try await Task.sleep(for: .milliseconds(40))
    }
}
