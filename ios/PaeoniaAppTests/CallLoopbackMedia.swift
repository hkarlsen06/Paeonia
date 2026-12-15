import AudioToolbox
import CoreVideo
import Foundation
@preconcurrency import LiveKitWebRTC
import Synchronization

/// A private audio device for one peer, like the Mac media probe. Feed and pull one
/// 10 ms mono buffer per tick on the same thread. Never open the system audio session.
nonisolated final class CallLoopbackAudio: NSObject, LKRTCAudioDevice, @unchecked Sendable {
    private let lock = NSLock()
    private var delegate: (any LKRTCAudioDeviceDelegate)?
    private var recording = false
    private var playing = false
    private var audible = 0
    private let tone: [Int16]

    init(frequency: Double) {
        tone = (0..<480).map { Int16(8_000 * sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    let deviceInputSampleRate = 48_000.0
    let deviceOutputSampleRate = 48_000.0
    let inputIOBufferDuration = 0.01
    let outputIOBufferDuration = 0.01
    let inputNumberOfChannels = 1
    let outputNumberOfChannels = 1
    let inputLatency = 0.0
    let outputLatency = 0.0

    var isInitialized: Bool { lock.withLock { delegate != nil } }
    var isPlayoutInitialized: Bool { isInitialized }
    var isRecordingInitialized: Bool { isInitialized }
    var isPlaying: Bool { lock.withLock { playing } }
    var isRecording: Bool { lock.withLock { recording } }
    var audibleFrames: Int { lock.withLock { audible } }

    func initialize(with delegate: any LKRTCAudioDeviceDelegate) -> Bool {
        lock.withLock { self.delegate = delegate }
        Thread.detachNewThread { [weak self] in self?.pump() }
        return true
    }

    @discardableResult
    func terminateDevice() -> Bool {
        lock.withLock {
            delegate = nil
            recording = false
            playing = false
        }
        return true
    }

    func initializePlayout() -> Bool { true }
    func initializeRecording() -> Bool { true }
    func startPlayout() -> Bool {
        lock.withLock { playing = true }
        return true
    }

    func startRecording() -> Bool {
        lock.withLock { recording = true }
        return true
    }

    func stopPlayout() -> Bool {
        lock.withLock { playing = false }
        return true
    }

    func stopRecording() -> Bool {
        lock.withLock { recording = false }
        return true
    }

    private func pump() {
        var next = Date.now
        var timestamp = AudioTimeStamp()
        timestamp.mFlags = .sampleTimeValid
        while true {
            let (device, sending, receiving) = lock.withLock { (self.delegate, recording, playing) }
            guard let device else { return }
            var flags = AudioUnitRenderActionFlags()
            if sending {
                withSamples(tone) { audio in
                    device.deliverRecordedData(&flags, &timestamp, 1, 480, audio, nil, nil)
                }
            }
            if receiving {
                let result = withSamples([Int16](repeating: 0, count: 480)) { audio in
                    device.getPlayoutData(&flags, &timestamp, 0, 480, audio)
                }
                if result.contains(where: { $0.magnitude > 128 }) {
                    lock.withLock { audible += 1 }
                }
            }
            timestamp.mSampleTime += 480
            next += 0.01
            Thread.sleep(until: next)
        }
    }

    @discardableResult
    private func withSamples(
        _ samples: [Int16], _ body: (UnsafeMutablePointer<AudioBufferList>) -> OSStatus
    ) -> [Int16] {
        var values = samples
        values.withUnsafeMutableBytes { bytes in
            let buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress)
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: buffer)
            _ = body(&list)
        }
        return values
    }
}

/// A received luma marker distinguishes the other peer's picture from a local preview.
nonisolated final class CallLoopbackRenderer: NSObject, LKRTCVideoRenderer {
    private let luma = Mutex<[UInt8]>([])

    func setSize(_ size: CGSize) {}

    func renderFrame(_ frame: LKRTCVideoFrame?) {
        guard let frame else { return }
        let value = frame.buffer.toI420().dataY[0]
        luma.withLock { $0.append(value) }
    }

    func saw(_ shade: UInt8) -> Bool {
        luma.withLock { $0.filter { abs(Int($0) - Int(shade)) < 20 }.count >= 2 }
    }
}

struct CallLoopbackVideo {
    let source: LKRTCVideoSource
    let capturer: LKRTCVideoCapturer
    let track: LKRTCVideoTrack

    init(factory: LKRTCPeerConnectionFactory) {
        source = factory.videoSource()
        capturer = LKRTCVideoCapturer(delegate: source)
        track = factory.videoTrack(with: source, trackId: "test-video")
    }

    func send(_ shade: UInt8) {
        var output: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &output)
        guard let output else { return }
        CVPixelBufferLockBaseAddress(output, [])
        for plane in 0...1 {
            let size = CVPixelBufferGetBytesPerRowOfPlane(output, plane) * CVPixelBufferGetHeightOfPlane(output, plane)
            if let address = CVPixelBufferGetBaseAddressOfPlane(output, plane) {
                memset(address, plane == 0 ? Int32(shade) : 128, size)
            }
        }
        CVPixelBufferUnlockBaseAddress(output, [])
        let frame = LKRTCVideoFrame(
            buffer: LKRTCCVPixelBuffer(pixelBuffer: output), rotation: ._0,
            timeStampNs: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        )
        source.capturer(capturer, didCapture: frame)
    }
}
