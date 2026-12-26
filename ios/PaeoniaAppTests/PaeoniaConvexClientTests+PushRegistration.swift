import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

extension PaeoniaConvexClientTests {
    /// APNs refused the token, so the server stopped sending to this phone. iOS still hands out the same one.
    @Test(arguments: [true, false])
    func aPhoneTheServerStoppedSendingToRegistersTheSameTokenAgain(isOn: Bool) async throws {
        let suiteName = "PaeoniaConvexClientTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let paths = Mutex<[String]>([])
        Self.answer { request in
            let body = (try? JSONSerialization.jsonObject(with: request.bodyData)) as? [String: Any]
            let path = body?["path"] as? String ?? ""
            paths.withLock { $0.append(path) }
            let value = path == "identity:is_user_device_on" ? "\(isOn)" : #""0F0F0F0F-0000-4000-8000-000000000001""#
            return (200, Data(#"{"status":"success","value":\#(value)}"#.utf8))
        }
        let registration = ConvexPushRegistrationService(
            client: Self.makeClient(), currentAccountID: { "user_a" },
            fingerprintStore: PushRegistrationFingerprintStore(channel: .device, defaults: defaults)
        )
        let token = String(repeating: "ab", count: 32)
        for _ in 1...3 { await registration.registerDevice(pushToken: token) }

        let register = "identity:register_user_device", check = "identity:is_user_device_on"
        #expect(paths.withLock { $0 } == (isOn ? [register, check] : [register, check, register]))
    }
}
