import Foundation
import Testing
@testable import PaeoniaApp

/// What a live connection takes from the relay: the partner's sealed frames, and only the relay's own
/// `welcome`, `joined` and `left` in plaintext. All keys and content are synthetic.
struct LiveRelayReceiveTests {
    @Test func plaintextFromThePartnerIsDropped() async throws {
        let (_, bob) = try EncryptionFixture.makePair()
        let plaintext = [
            #"{"type":"live","id":"s1","points":[[1,2,0,0,0]]}"#,
            #"{"type":"hello","role":"drawing","needsCanvas":true}"#,
            #"{"game":"draw_and_guess","message":{"word":"canary"}}"#,
            #"{"presence":{"from":"x","here":true}}"#,
        ]
        for text in plaintext {
            #expect(await WidgetLiveConnection.receive(text, room: .canvas, encryption: bob) == nil)
            #expect(await WidgetLiveConnection.receive(text, room: .game(.drawAndGuess), encryption: bob) == nil)
            #expect(await WidgetLiveConnection.receive(text, room: .presence, encryption: bob) == nil)
        }
    }

    @Test func theRelaysOwnMessagesPassWithTheirRelayFieldsOnly() async throws {
        let (_, bob) = try EncryptionFixture.makePair()
        let welcome = #"{"type":"welcome","id":"sock","peers":1,"upserts":"AAAA","needsCanvas":true}"#
        let received = await WidgetLiveConnection.receive(welcome, room: .canvas, encryption: bob)
        guard case let .live(message)? = received?.incoming else {
            Issue.record("Expected the relay's welcome")
            return
        }
        #expect(received?.opened == nil)
        #expect(message == WidgetLiveMessage(type: .welcome, id: "sock", peers: 1))
    }

    @Test func thePartnersSealedFrameOpensAndOneClaimingToBeTheRelayIsDropped() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var seal = LiveFrameSeal(room: .canvas, encryption: alice)
        let hello = try seal.seal(#"{"type":"hello","role":"drawing"}"#)
        let received = await WidgetLiveConnection.receive(hello, room: .canvas, encryption: bob)
        guard case let .live(message)? = received?.incoming else {
            Issue.record("Expected the partner's hello")
            return
        }
        #expect(message.type == .hello && message.role == "drawing")
        #expect(received?.opened != nil)

        let forged = try seal.seal(#"{"type":"left","id":"sock","reason":"closed"}"#)
        #expect(await WidgetLiveConnection.receive(forged, room: .canvas, encryption: bob) == nil)
        // A sealed live frame never travels in the call's room, whose frames `CallSignalSeal` seals.
        var call = LiveFrameSeal(room: .call, encryption: alice)
        let sealedInCallRoom = try call.seal("{}")
        #expect(await WidgetLiveConnection.receive(sealedInCallRoom, room: .call, encryption: bob) == nil)
    }

    @Test func aCallFramePassesInTheCallRoomOnly() async throws {
        let (_, bob) = try EncryptionFixture.makePair()
        let call = #"{"call":{"call_id":"8F0C1F3A-4C41-4E0B-9D0E-7B0C2A1D5E6F","sealed":"p1.s.x"}}"#
        guard case .call? = await WidgetLiveConnection.receive(call, room: .call, encryption: bob)?.incoming else {
            Issue.record("Expected the call frame, which CallRelay opens")
            return
        }
        #expect(await WidgetLiveConnection.receive(call, room: .canvas, encryption: bob) == nil)
    }
}
