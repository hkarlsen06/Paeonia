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
}
