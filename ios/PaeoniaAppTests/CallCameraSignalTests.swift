import Foundation
import Testing
@testable import PaeoniaApp

struct CallCameraSignalTests {
    @Test func theCameraMessageCarriesEachLaneAndTheMainOne() throws {
        let callID = UUID()
        func message(_ fields: String) -> Data {
            Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"camera",\#(fields)}"#.utf8)
        }
        let sending = CallCameraSending(states: CallByLane(first: .paused, second: .on), main: .second)
        let wire = message(#""first":"paused","second":"on","main":"second""#)
        #expect(try JSONDecoder().decode(CallSignal.self, from: wire).message == .camera(sending))

        let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: .camera(sending)))
        #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == .camera(sending))

        for fields in [#""first":"on","second":"off","main":"third""#, #""first":"on","main":"first""#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: message(fields)) }
        }
    }

    @Test func theBothMessageCarriesTheTurnOfTheStartOrNoneWhenItStopped() throws {
        let callID = UUID()
        for (fields, turn) in [(#","turn":3"#, Int?.some(3)), ("", nil)] {
            let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"both"\#(fields)}"#.utf8)
            #expect(try JSONDecoder().decode(CallSignal.self, from: wire).message == .bothCameras(turn: turn))
            let data = try JSONEncoder().encode(
                CallSignal(callID: callID, devicesVersion: 2, message: .bothCameras(turn: turn)))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == .bothCameras(turn: turn))
        }
    }

    @Test func theScreenMessageCarriesTheShareTurnAndHowThePhoneLiesFromItsScreen() throws {
        let callID = UUID()
        let cases: [(String, CallSignal.Message)] = [
            (#","turn":3,"sideways":"left""#, .screen(turn: 3, sideways: CallShareSideways(turn: .left))),
            (#","turn":3,"sideways":"right","by_face":true"#,
             .screen(turn: 3, sideways: CallShareSideways(turn: .right, isFaces: true))),
            (#","turn":3"#, .screen(turn: 3, sideways: CallShareSideways())),
            ("", .screen(turn: nil, sideways: CallShareSideways())),
        ]
        for (fields, message) in cases {
            let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"screen"\#(fields)}"#.utf8)
            #expect(try JSONDecoder().decode(CallSignal.self, from: wire).message == message)
            let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: message))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == message)
        }
        let upsideDown = Data(
            #"{"call_id":"\#(callID)","devices_version":2,"type":"screen","turn":3,"sideways":"down"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: upsideDown) }
    }

    @Test func theHoldMessageSaysWhetherThePhoneIsOnItsSideAndTheShapesOfItsStripAndScreen() throws {
        let callID = UUID()
        for isTurned in [false, true] {
            let fields = #""type":"hold","turned":\#(isTurned),"strip":1.22,"screen":0.5"#
            let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,\#(fields)}"#.utf8)
            let shapes = CallScreenShapes(strip: 1.22, screen: 0.5)
            let message = CallSignal.Message.hold(isTurned: isTurned, shapes: shapes)
            #expect(try JSONDecoder().decode(CallSignal.self, from: wire).message == message)
            let data = try JSONEncoder().encode(CallSignal(callID: callID, devicesVersion: 2, message: message))
            #expect(try JSONDecoder().decode(CallSignal.self, from: data).message == message)
        }
        let unlaidOut = Data(
            #"{"call_id":"\#(callID)","devices_version":2,"type":"hold","turned":false,"strip":1.33}"#.utf8)
        #expect(
            try JSONDecoder().decode(CallSignal.self, from: unlaidOut).message
                == .hold(isTurned: false, shapes: CallScreenShapes(strip: 1.33, screen: nil)))
        for fields in [#""type":"hold""#, #""type":"hold","turned":false"#] {
            let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,\#(fields)}"#.utf8)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CallSignal.self, from: wire) }
        }
    }

    @Test func aStripFromAnotherScreenIsKeptWithinWhatAPictureCanBeCutTo() throws {
        let wire = Data(
            #"{"call_id":"\#(UUID())","devices_version":2,"type":"hold","turned":false,"strip":9.0,"screen":0.2}"#
                .utf8)
        let message = try JSONDecoder().decode(CallSignal.self, from: wire).message
        let allowed = CallStripShape.allowed
        let shapes = CallScreenShapes(strip: allowed.upperBound, screen: allowed.lowerBound)
        #expect(message == .hold(isTurned: false, shapes: shapes))
    }

    /// The partner's stage slides a camera in from the tap, before its first frame.
    @Test func theCameraMessageSaysACameraStartsBeforeItSends() throws {
        let callID = UUID()
        let fields = #""first":"on","second":"starting","main":"second""#
        let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"camera",\#(fields)}"#.utf8)
        let sending = CallCameraSending(states: CallByLane(first: .on, second: .starting), main: .second)
        let signal = CallSignal(callID: callID, devicesVersion: 2, message: .camera(sending))
        #expect(try JSONDecoder().decode(CallSignal.self, from: wire) == signal)
        #expect(try JSONDecoder().decode(CallSignal.self, from: JSONEncoder().encode(signal)) == signal)
    }

    /// The square front camera's lane, whose picture the partner's screen lets take any shape.
    @Test func theCameraMessageNamesTheLaneThatTakesAnyShape() throws {
        let callID = UUID()
        let fields = #""first":"on","second":"on","main":"first","any_shape":"second""#
        let wire = Data(#"{"call_id":"\#(callID)","devices_version":2,"type":"camera",\#(fields)}"#.utf8)
        let sending = CallCameraSending(states: CallByLane(first: .on, second: .on), main: .first, anyShape: .second)
        let signal = CallSignal(callID: callID, devicesVersion: 2, message: .camera(sending))
        #expect(try JSONDecoder().decode(CallSignal.self, from: wire) == signal)
        #expect(try JSONDecoder().decode(CallSignal.self, from: JSONEncoder().encode(signal)) == signal)
    }
}
