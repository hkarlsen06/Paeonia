import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct EncryptionExplanationTests {
    @Test func theExplanationNeedsEvidenceForTheCurrentDevice() {
        let device = UUID()
        let other = UUID()
        var model = EncryptionScreenModel(state: .init(devices: [
            .init(id: device, current: true, added: nil),
            .init(id: other, current: false, added: nil),
        ]))
        #expect(EncryptionCheckReason(model) == .paired)
        model.state.change = .own
        // Restoring an earlier key can also lead to a local-only save offer.
        model.state.rotationRecovery = .later(device)
        #expect(EncryptionCheckReason(model) == .own)
        model.deviceChange = .signedOutOthers(other)
        #expect(EncryptionCheckReason(model) == .own)
        model.deviceChange = EncryptionDeviceChange(.startingOver, state: model.state)
        #expect(EncryptionCheckReason(model) == .startedOver)
        #expect(EncryptionDeviceChange(.removing, state: model.state) == nil)
        model.state.rotationRecovery = .offer(device)
        model.deviceChange = EncryptionDeviceChange(.removing, state: model.state)
        #expect(EncryptionCheckReason(model) == .signedOut)
        model.state.change = .partner
        #expect(EncryptionCheckReason(model) == .partner)
        model.state.change = .both
        #expect(EncryptionCheckReason(model) == .both)
        model.state.change = .connection
        #expect(EncryptionCheckReason(model) == .connection)
    }
}
