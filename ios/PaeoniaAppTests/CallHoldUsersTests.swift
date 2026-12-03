import Testing
@testable import PaeoniaApp

struct CallHoldUsersTests {
    /// A user that leaves while others stay, such as a share that ends during a video call, must not stop the
    /// accelerometer, or the back camera turns by gravity's last hold while the face turns the call.
    @Test func theSensorRunsFromTheFirstUserUntilTheLastLeaves() {
        var users = CallHoldSensor.Users()
        #expect(users.set(true, by: .session) == .start)
        #expect(users.set(true, by: .camera) == nil)
        #expect(users.set(true, by: .callScreen) == nil)
        #expect(users.set(true, by: .screen) == nil)
        #expect(users.set(true, by: .screen) == nil)
        #expect(users.set(false, by: .screen) == nil)
        #expect(users.set(false, by: .camera) == nil)
        #expect(users.set(false, by: .callScreen) == nil)
        #expect(users.set(false, by: .session) == .stop)
        #expect(users.set(false, by: .session) == nil)
        #expect(users.set(true, by: .camera) == .start)
    }
}
