import Foundation
@preconcurrency import LiveKitWebRTC

/// One of the two streams a phone sends its cameras on. A lane carries whichever lens the sender
/// puts on it, and it keeps its media section and its track for the whole call.
nonisolated enum CallCameraLane: CaseIterable, Hashable, Sendable {
    case first
    case second
}

/// One video stream of the call, the same on both phones.
///
/// `allCases` is the order of the offer's video media sections after audio. Nothing else may list
/// the roles or count video transceivers: every place that turns a section's position into a role
/// goes through `CallVideoSections`.
nonisolated enum CallVideoRole: Hashable, Sendable, CaseIterable {
    case camera(CallCameraLane)
    case screen

    static let allCases: [Self] = [.camera(.first), .screen, .camera(.second)]
}

/// The call's video transceivers by role, read from one connection. Built fresh wherever it is
/// needed, so a replaced connection never leaves a stale copy.
nonisolated struct CallVideoSections {
    let transceivers: [CallVideoRole: LKRTCRtpTransceiver]

    /// Section ids by role are known once the connection has a description. Stats name a section
    /// by it.
    var roleByMid: [String: CallVideoRole] {
        Dictionary(uniqueKeysWithValues: transceivers.compactMap { role, transceiver in
            transceiver.mid.isEmpty ? nil : (transceiver.mid, role)
        })
    }

    /// Nil unless the connection has exactly the table's video sections. The answerer refuses
    /// an offer with another count, such as one from a build with another table.
    init?(_ transceivers: [LKRTCRtpTransceiver]) {
        let videos = transceivers.filter { $0.mediaType == .video }
        guard videos.count == CallVideoRole.allCases.count else { return nil }
        self.transceivers = Dictionary(uniqueKeysWithValues: zip(CallVideoRole.allCases, videos).map { ($0, $1) })
    }

    /// The offerer's sections, added in table order after its audio.
    static func add(to connection: LKRTCPeerConnection, init transceiverInit: LKRTCRtpTransceiverInit) -> Self? {
        for _ in CallVideoRole.allCases {
            guard connection.addTransceiver(of: .video, init: transceiverInit) != nil else { return nil }
        }
        return Self(connection.transceivers)
    }
}
