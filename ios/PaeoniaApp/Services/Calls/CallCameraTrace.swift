import OSLog
import QuartzCore

/// Measures what a change of either phone's cameras costs the main thread, for the hitch a phone showed as
/// its back camera started. Each timed step is an interval in Instruments' `CallCameras` category and, from
/// 4 ms, a line in `CallStats`. For a few seconds after a change, which covers a second camera's start, a
/// display link watches the main run loop, and any gap over 50 ms between two of its frames is logged in
/// `CallStats` with the steps and marks that ran inside it. Every line starts `camera timing:`.
@MainActor
final class CallCameraTrace: NSObject {
    static let shared = CallCameraTrace()

    private nonisolated static let logger = Logger(subsystem: "no.paeonia.app", category: "CallStats")
    private static let signposter = OSSignposter(subsystem: "no.paeonia.app", category: "CallCameras")
    private static let stall: CFTimeInterval = 0.05
    private static let loggedStep: CFTimeInterval = 0.004
    private static let watchLength: CFTimeInterval = 4

    private var link: CADisplayLink?
    private var watchesUntil: CFTimeInterval = 0
    private var lastFrame: CFTimeInterval?
    /// What ran on the main thread since the display link's last frame.
    private var ran: [String] = []

    /// Runs `body` as a timed step.
    func step<Result>(_ name: StaticString, _ detail: @autoclosure () -> String = "", _ body: () -> Result) -> Result {
        let interval = Self.signposter.beginInterval(name)
        let start = CACurrentMediaTime()
        let result = body()
        let took = CACurrentMediaTime() - start
        Self.signposter.endInterval(name, interval)
        let line = "\(name)\(detail()) \(Self.milliseconds(took))"
        if link != nil { ran.append(line) }
        if took >= Self.loggedStep {
            Self.note("\(line) on the main thread")
        }
        return result
    }

    /// Notes something that happened on the main thread, such as a change SwiftUI redraws for, so a stall
    /// after it names it.
    func mark(_ what: @autoclosure () -> String) {
        guard link != nil else { return }
        ran.append(what())
    }

    /// The cameras change: watch the main thread for the next few seconds.
    func watch(_ why: String) {
        watchesUntil = CACurrentMediaTime() + Self.watchLength
        Self.note("\(why), watching the main thread")
        guard link == nil else {
            ran.append(why)
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = nil
        ran = [why]
    }

    /// The call ended, so nothing is left to watch.
    func stop() {
        link?.invalidate()
        link = nil
        ran = []
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        if let lastFrame, now - lastFrame > Self.stall {
            let what = ran.isEmpty ? "nothing timed, so SwiftUI, layout or a callback" : ran.joined(separator: ", ")
            Self.note("main thread stalled \(Self.milliseconds(now - lastFrame)) after \(what)")
        }
        lastFrame = now
        ran = []
        if now > watchesUntil {
            link.invalidate()
            self.link = nil
        }
    }

    /// Logs `line` in `CallStats` after `camera timing:`, from any thread.
    nonisolated static func note(_ line: String) {
        logger.notice("camera timing: \(line, privacy: .public)")
    }

    nonisolated static func milliseconds(_ seconds: CFTimeInterval) -> String {
        "\(Int((seconds * 1_000).rounded())) ms"
    }
}
