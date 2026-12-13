import SwiftUI

/// What the call is doing, in a few words: "Calling…", "Calling you", "Video calling you" for
/// the partner's video call, the running call time, or why it ended.
struct CallStatusLine: View {
    let phase: CallPhase
    let direction: CallDirection
    var isVideo = false
    var font: Font = PaeoniaTypography.body
    var color: Color = .paeoniaTextSecondary
    /// Pauses the 1 Hz timer while covered by an opaque surface such as sleep mode.
    var isPaused = false

    var body: some View {
        Group {
            switch phase {
            case let .active(since):
                // Counts every second from when the call was answered.
                if isPaused {
                    Text(verbatim: Self.elapsed(since: since, now: .now))
                        .monospacedDigit()
                } else {
                    TimelineView(.periodic(from: since, by: 1)) { context in
                        Text(verbatim: Self.elapsed(since: since, now: context.date))
                            .monospacedDigit()
                    }
                }
            default:
                if let text = Self.text(for: phase, direction: direction, isVideo: isVideo) { Text(text) }
            }
        }
        .font(font)
        .foregroundStyle(color)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .contentTransition(.opacity)
    }

    /// The line for every phase but a running call, which shows its time instead.
    static func text(
        for phase: CallPhase, direction: CallDirection, isVideo: Bool = false
    ) -> LocalizedStringResource? {
        switch phase {
        case .ringing:
            switch direction {
            case .incoming: isVideo ? .callsStatusVideoCallingYou : .callsStatusCallingYou
            case .outgoing: .callsStatusCalling
            }
        case .connecting: .callsStatusConnecting
        case .active: nil
        case .reconnecting: .callsStatusReconnecting
        case let .ended(reason): text(for: reason)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func text(for reason: CallEndReason) -> LocalizedStringResource {
        switch reason {
        case .hungUp: .callsEndedHungUp
        case .noAnswer: .callsEndedNoAnswer
        case .couldNotRing: .callsEndedCouldNotRing
        case .partnerCouldNotAnswer: .callsEndedCouldNotAnswer
        case .missed: .callsEndedMissed
        case .answeredElsewhere: .callsEndedAnsweredElsewhere
        case .declinedElsewhere: .callsEndedDeclinedElsewhere
        case .movedElsewhere: .callsEndedMovedElsewhere
        case let .failed(failure): text(for: failure)
        }
    }

    /// Only `offline` talks about the connection. The rest can happen on a working one.
    static func text(for failure: CallFailure) -> LocalizedStringResource {
        switch failure {
        case .offline: .callsFailedOffline
        case .couldNotConnect: .callsFailedCouldNotConnect
        case .microphoneDenied: .callsFailedMicrophone
        case .notPartner: .callsFailedNotPartner
        case .oldName: .callsFailedOldName
        case .tooManyCalls: .callsFailedTooManyCalls
        case .relayUnavailable: .callsFailedRelayUnavailable
        case .other: .callsFailedOther
        }
    }

    /// "4:07", or "1:02:09" past an hour.
    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        let duration = Duration.seconds(seconds)
        return seconds >= 3_600
            ? duration.formatted(.time(pattern: .hourMinuteSecond))
            : duration.formatted(.time(pattern: .minuteSecond))
    }
}
