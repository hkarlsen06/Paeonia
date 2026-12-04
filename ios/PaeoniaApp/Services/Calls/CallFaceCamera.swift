import AVFoundation
@preconcurrency import LiveKitWebRTC
import os
import QuartzCore

/// The front camera's faces, which tell `CallHoldSensor` how the person looks at the screen (`CallFaceHold`). One
/// metadata output on the call's capture session, connected to the front camera's metadata port after each of its
/// starts, because a start replaces the camera's input and its connections go with it, and LiveKit adds inputs with no
/// connections on either kind of session (face probe, 2026-12-03). The camera reports 30 times a second while it sees
/// a face and not at all while it sees none. Each start is a run of its own (`begin`), and a report counts only when
/// it came through that run's connection while the run is live, so neither a report on its way after a stop nor a
/// start that ends after a stop can turn the call.
nonisolated final class CallFaceCamera: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    static let shared = CallFaceCamera()

    private static let queue = DispatchQueue(label: "no.paeonia.calls.faces", qos: .userInitiated)
    private static let logInterval: CFTimeInterval = 2
    private let output = AVCaptureMetadataOutput()
    private let runs = OSAllocatedUnfairLock(initialState: Runs())

    private struct Runs {
        /// The run whose reports count, nil while the front camera is stopped.
        var live: Int?
        var last = 0
        /// The connection the faces come through, and the run that made it.
        var connection: ObjectIdentifier?
        var connectionRun: Int?
        /// Minimum time between processed face reports, raised under thermal pressure so orientation
        /// keeps working while cutting metadata processing and main-thread dispatches.
        var minSampleInterval: CFTimeInterval = 0
    }

    /// Lowers face-processing cadence as the phone warms, staying well below `CallFaceHold.lostAfter`
    /// (0.25 s) so face-based orientation keeps working smoothly.
    func setHeat(_ heat: CallHeat) {
        let interval: CFTimeInterval = switch heat {
        case .normal: 0
        case .fair: 0.08
        case .warm, .hot: 0.12
        }
        runs.withLock { $0.minSampleInterval = interval }
    }

    /// A start of the front camera: its run, which `attach` and the reports carry.
    func begin() -> Int {
        runs.withLock {
            $0.last += 1
            $0.live = $0.last
            return $0.last
        }
    }
    /// Touched only on `queue`.
    private var lastLogAt: CFTimeInterval = 0
    private var lastSampleAt: CFTimeInterval = 0

    /// Connects the faces of `device`, the front camera that just started on `session` as `run`, on LiveKit's capture
    /// session queue behind the start, unless the camera stopped since.
    func attach(to session: AVCaptureSession, device: AVCaptureDevice, run: Int) {
        nonisolated(unsafe) let (session, device) = (session, device)
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            guard self.runs.withLock({ $0.live == run }) else { return }
            self.connect(session, device, run: run)
        }
    }

    /// A front camera start is under way or running.
    var isLive: Bool {
        runs.withLock { $0.live != nil }
    }

    /// The front camera stopped: no report from before counts any more.
    func stop() {
        runs.withLock { $0.live = nil }
    }

    private func connect(_ session: AVCaptureSession, _ device: AVCaptureDevice, run: Int) {
        guard let input = session.inputs.lazy.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: {
            $0.device === device
        }) else { return }
        let ports = input.ports(for: .metadataObject, sourceDeviceType: device.deviceType, sourceDevicePosition: .front)
        if let connection = output.connections.first(where: { $0.inputPorts.contains { ports.contains($0) } }) {
            let id = ObjectIdentifier(connection)
            runs.withLock { ($0.connection, $0.connectionRun) = (id, run) }
            return
        }
        session.beginConfiguration()
        defer {
            session.commitConfiguration()
            if output.availableMetadataObjectTypes.contains(.face) {
                output.setMetadataObjectsDelegate(self, queue: Self.queue)
                output.metadataObjectTypes = [.face]
            }
            CallCameraTrace.note("faces \(output.metadataObjectTypes.contains(.face) ? "connected" : "unavailable")")
        }
        connect(session, ports.first, run: run)
    }

    private func connect(_ session: AVCaptureSession, _ port: AVCaptureInput.Port?, run: Int) {
        if !session.outputs.contains(output) {
            guard session.canAddOutput(output) else { return }
            session.addOutputWithNoConnections(output)
        }
        for connection in output.connections {
            session.removeConnection(connection)
        }
        guard let port else { return }
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { return }
        session.addConnection(connection)
        let id = ObjectIdentifier(connection)
        runs.withLock { ($0.connection, $0.connectionRun) = (id, run) }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let now = CACurrentMediaTime()
        let from = ObjectIdentifier(connection)
        let check: (run: Int, minInterval: CFTimeInterval)? = runs.withLock {
            guard $0.connection == from && $0.connectionRun == $0.live, let live = $0.live else { return nil }
            return (live, $0.minSampleInterval)
        }
        guard let check, now - lastSampleAt >= check.minInterval else { return }
        let faces = objects.compactMap { $0 as? AVMetadataFaceObject }.filter(\.hasRollAngle)
        guard let roll = CallFaceHold.roll(ofLargest: faces.map { ($0.bounds, Double($0.rollAngle)) }) else { return }
        lastSampleAt = now
        let run = check.run
        let logs = now - lastLogAt >= Self.logInterval
        if logs { lastLogAt = now }
        let count = faces.count
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard self.runs.withLock(\.live) == run else { return }
                CallHoldSensor.shared.faceSeen(roll: roll)
                guard logs else { return }
                CallStatsLog.note(
                    "face roll \(Int(roll))° of \(count) faces, hold \(CallHoldSensor.hold)"
                        + ", gravity \(CallHoldSensor.gravityHold.map { "\($0)" } ?? "unknown")"
                        + ", world \(CallHoldSensor.worldHold)")
            }
        }
    }
}
