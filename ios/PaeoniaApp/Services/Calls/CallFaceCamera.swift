import AVFoundation
@preconcurrency import LiveKitWebRTC
import os
import QuartzCore

/// The front camera's faces, which tell `CallHoldSensor` how the person looks at the screen (`CallFaceHold`). One
/// metadata output on the call's capture session, connected to the front camera's metadata port after each of its
/// starts, because a start replaces the camera's input and its connections go with it, and LiveKit adds inputs with no
/// connections on either kind of session (face probe, 2026-12-03). The camera reports 30 times a second while it sees
/// a face and not at all while it sees none. Each start is a run of its own, and a report counts only while its run
/// is the live one, so a report still on its way after a stop can't turn the call.
nonisolated final class CallFaceCamera: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    static let shared = CallFaceCamera()

    private static let queue = DispatchQueue(label: "no.paeonia.calls.faces", qos: .userInitiated)
    private static let logInterval: CFTimeInterval = 2
    private let output = AVCaptureMetadataOutput()
    /// The run whose reports count, nil while the front camera is stopped, and the last run started.
    private let runs = OSAllocatedUnfairLock(initialState: (live: Int?.none, last: 0))
    /// Touched only on `queue`.
    private var lastLogAt: CFTimeInterval = 0

    /// Connects the faces of `device`, the front camera that just started on `session`, on LiveKit's capture session
    /// queue behind the start.
    func attach(to session: AVCaptureSession, device: AVCaptureDevice) {
        nonisolated(unsafe) let (session, device) = (session, device)
        runs.withLock { $0.last += 1; $0.live = $0.last }
        LKRTCDispatcher.dispatchAsync(on: .typeCaptureSession) { @Sendable in
            self.connect(session, device)
        }
    }

    /// The front camera stopped: no report from before counts any more.
    func stop() {
        runs.withLock { $0.live = nil }
    }

    private func connect(_ session: AVCaptureSession, _ device: AVCaptureDevice) {
        guard let input = session.inputs.lazy.compactMap({ $0 as? AVCaptureDeviceInput }).first(where: {
            $0.device === device
        }) else { return }
        let ports = input.ports(for: .metadataObject, sourceDeviceType: device.deviceType, sourceDevicePosition: .front)
        if output.connections.contains(where: { $0.inputPorts.contains { ports.contains($0) } }) { return }
        session.beginConfiguration()
        defer {
            session.commitConfiguration()
            if output.availableMetadataObjectTypes.contains(.face) {
                output.setMetadataObjectsDelegate(self, queue: Self.queue)
                output.metadataObjectTypes = [.face]
            }
            CallCameraTrace.note("faces \(output.metadataObjectTypes.contains(.face) ? "connected" : "unavailable")")
        }
        connect(session, ports.first)
    }

    private func connect(_ session: AVCaptureSession, _ port: AVCaptureInput.Port?) {
        if !session.outputs.contains(output) { session.addOutputWithNoConnections(output) }
        for connection in output.connections {
            session.removeConnection(connection)
        }
        guard let port else { return }
        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        if session.canAddConnection(connection) { session.addConnection(connection) }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let faces = objects.compactMap { $0 as? AVMetadataFaceObject }.filter(\.hasRollAngle)
        guard let run = runs.withLock(\.live),
              let roll = CallFaceHold.roll(ofLargest: faces.map { ($0.bounds, Double($0.rollAngle)) }) else { return }
        let now = CACurrentMediaTime()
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
