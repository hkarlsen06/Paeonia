import Observation
import SwiftUI

@MainActor
protocol EncryptionPairQRCamera: AnyObject {
    var isSupported: Bool { get }
    func authorize() async -> Bool
    func start(read: @escaping (EncryptionPairQR.Symbol?) -> Void, unavailable: @escaping () -> Void) throws
    func stop()
}

/// One presentation. Only a tap on Scan supplies a callback and can ask for camera access.
@MainActor
@Observable
final class EncryptionPairQRSession<Camera: EncryptionPairQRCamera>: Identifiable {
    enum Phase {
        case showing(CGImage?)
        case waiting, requesting, authorized
        case scanning(UUID)
        case problem(Problem)
        case scanned, closed
    }

    enum Problem {
        case denied, unavailable, invalid, ownCode
    }

    let camera: Camera
    private(set) var phase = Phase.waiting
    private let own: EncryptionPairQR
    private let onScan: ((String) -> Void)?
    private var scene: ScenePhase = .inactive

    init(own: EncryptionPairQR, camera: Camera, onScan: ((String) -> Void)?) {
        self.own = own
        self.camera = camera
        self.onScan = onScan
    }

    var showsOwnCode: Bool { onScan == nil }

    var isClosed: Bool {
        switch phase {
        case .closed, .scanned: true
        default: false
        }
    }

    var isPreparing: Bool {
        switch phase {
        case .waiting: scene == .active
        case .requesting: true
        default: false
        }
    }

    func sceneChanged(to scene: ScenePhase) {
        self.scene = scene
        if scene == .background {
            close()
        } else if scene == .inactive {
            if case .scanning = phase { close() }
        } else if scene == .active, case .authorized = phase {
            start()
        }
    }

    func prepare() async {
        guard case .waiting = phase, scene == .active, !Task.isCancelled else { return }
        if showsOwnCode {
            let image = await own.render()
            guard case .waiting = phase, !Task.isCancelled else { return }
            phase = .showing(image)
            return
        }
        await requestCamera()
    }

    private func requestCamera() async {
        guard camera.isSupported else {
            phase = .problem(.unavailable)
            return
        }
        phase = .requesting
        let allowed = await camera.authorize()
        guard case .requesting = phase else { return }
        guard !Task.isCancelled else {
            close()
            return
        }
        guard allowed else {
            phase = .problem(.denied)
            return
        }
        // A system permission prompt can leave the scene inactive until after the reply.
        phase = .authorized
        if scene == .active { start() }
    }

    func retry() {
        guard case .problem = phase else { return }
        phase = .waiting
    }

    func close() {
        guard !isClosed else { return }
        let previous = phase
        phase = .closed
        if case .scanning = previous { camera.stop() }
    }

    private func start() {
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
        switch observation.map(own.read) ?? .invalid {
        case let .code(digits):
            phase = .scanned
            camera.stop()
            onScan?(digits)
        case .invalid: fail(.invalid)
        case .ownCode: fail(.ownCode)
        }
    }

    private func fail(_ problem: Problem) {
        phase = .problem(problem)
        camera.stop()
    }
}

private extension EncryptionPairQR {
    @concurrent
    func render() async -> CGImage? {
        image()
    }
}
