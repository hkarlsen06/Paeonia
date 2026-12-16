import Observation
import SwiftUI

/// The permission request, preview and result share the same privacy boundary.
/// Losing it closes the attempt, even if the camera still has a frame in flight.
@propertyWrapper
struct PairingCameraScene: DynamicProperty {
    @Environment(\.scenePhase) private var phase
    @Environment(\.isSceneCaptured) private var captured

    var wrappedValue: ScenePhase {
        Self.effectivePhase(phase, locked: AppLockModel.shared.isLocked, captured: captured)
    }

    static func effectivePhase(_ phase: ScenePhase, locked: Bool, captured: Bool) -> ScenePhase {
        locked || captured ? .background : phase
    }
}

@MainActor
protocol EncryptionPairQRCamera: AnyObject {
    var isSupported: Bool { get }
    func authorize() async -> Bool
    func start(read: @escaping (EncryptionPairQR.Symbol?) -> Void, unavailable: @escaping () -> Void) throws
    func stop()
}

/// One tap on Scan owns the permission request and the resulting sheet.
@MainActor
@Observable
final class EncryptionPairQRSession<Camera: EncryptionPairQRCamera>: Identifiable {
    enum Phase {
        case requesting, permission(granted: Bool)
        case waiting
        case scanning(UUID)
        case problem(Problem)
        case scanned, manual, closed
    }

    enum Problem {
        case denied, unavailable, invalid, ownCode
    }

    let camera: Camera
    private(set) var phase = Phase.requesting
    private let decode: (EncryptionPairQR.Symbol) -> EncryptionPairQR.Scan
    private let onScan: (String) -> Void
    private var scene: ScenePhase = .inactive

    init(comparison: PartnerComparison, camera: Camera, onScan: @escaping (String) -> Void) {
        self.decode = { EncryptionPairQR.read($0, comparison: comparison) }
        self.camera = camera
        self.onScan = onScan
    }

    init(camera: Camera, onInvitation: @escaping (String) -> Void) {
        self.decode = EncryptionPairQR.readInvitation
        self.camera = camera
        self.onScan = onInvitation
    }

    var isClosed: Bool {
        switch phase {
        case .closed, .scanned, .manual: true
        default: false
        }
    }

    var shouldPresent: Bool {
        switch phase {
        case .requesting, .permission: false
        default: !isClosed
        }
    }

    var isPreparing: Bool {
        guard case .waiting = phase else { return false }
        return scene == .active
    }

    var canRetry: Bool {
        guard case let .problem(problem) = phase else { return false }
        return problem != .denied && camera.isSupported
    }

    func sceneChanged(to scene: ScenePhase) {
        self.scene = scene
        if scene == .background {
            close()
        } else if scene == .inactive {
            if case .scanning = phase { close() }
        } else {
            presentIfActive()
        }
    }

    // Ask from the button. The permission prompt can deactivate the scene in
    // the middle of a sheet's presentation, or outlive the sheet's loading view.
    func requestCamera() async {
        guard case .requesting = phase else { return }
        guard scene == .active, !Task.isCancelled else {
            close()
            return
        }
        guard camera.isSupported else {
            phase = .problem(.unavailable)
            return
        }
        let allowed = await camera.authorize()
        guard case .requesting = phase else { return }
        guard !Task.isCancelled else {
            close()
            return
        }
        phase = .permission(granted: allowed)
        presentIfActive()
    }

    private func presentIfActive() {
        guard scene == .active, case let .permission(allowed) = phase else { return }
        phase = allowed ? .waiting : .problem(.denied)
    }

    func retry() {
        guard canRetry else { return }
        phase = .waiting
    }

    func close(manual: Bool = false) {
        guard !isClosed else { return }
        let previous = phase
        phase = manual ? .manual : .closed
        if case .scanning = previous { camera.stop() }
    }

    func start() {
        guard isPreparing, !Task.isCancelled else { return }
        let attempt = UUID()
        phase = .scanning(attempt)
        do {
            try camera.start { [weak self] observation in
                guard let self, self.isScanning(attempt) else { return }
                self.read(observation)
            } unavailable: { [weak self] in
                guard let self, self.isScanning(attempt) else { return }
                self.fail(.unavailable)
            }
        } catch {
            if isScanning(attempt) { fail(.unavailable) }
        }
    }

    private func isScanning(_ attempt: UUID) -> Bool {
        guard case let .scanning(current) = phase else { return false }
        return current == attempt && scene == .active
    }

    private func read(_ observation: EncryptionPairQR.Symbol?) {
        guard let observation else {
            fail(.invalid)
            return
        }
        switch decode(observation) {
        case let .code(value):
            phase = .scanned
            camera.stop()
            onScan(value)
        case .invalid: fail(.invalid)
        case .ownCode: fail(.ownCode)
        }
    }

    private func fail(_ problem: Problem) {
        phase = .problem(problem)
        camera.stop()
    }
}
