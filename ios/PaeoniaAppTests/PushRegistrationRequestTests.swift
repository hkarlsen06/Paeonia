import Foundation
import Testing
@testable import PaeoniaApp

struct PushRegistrationRequestTests {
    private func encoded(voipPushToken: String?) throws -> [String: Any] {
        let request = RegisterDeviceRequest(
            pushToken: "apns-token",
            apnsEnvironment: "sandbox",
            locale: nil,
            timeZoneID: "Europe/Oslo",
            appVersion: nil,
            voipPushToken: voipPushToken
        )
        let data = try JSONEncoder().encode(request)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// `register_user_device` requires `p_voip_push_token` and accepts null. A registration
    /// that leaves the key out fails with "Object is missing the required field".
    @Test func sendsNullVoIPTokenWhenThePhoneHasNone() throws {
        let json = try encoded(voipPushToken: nil)
        #expect(json["p_voip_push_token"] is NSNull)
        #expect(Set(json.keys) == [
            "p_platform", "p_push_token", "p_apns_environment", "p_time_zone_id", "p_voip_push_token",
            "p_open_when", "p_location_asks",
        ])
        #expect(json["p_open_when"] as? Bool == true)
    }

    @Test func sendsTheVoIPTokenWhenThePhoneHasOne() throws {
        let json = try encoded(voipPushToken: "voip-token")
        #expect(json["p_voip_push_token"] as? String == "voip-token")
    }
}
