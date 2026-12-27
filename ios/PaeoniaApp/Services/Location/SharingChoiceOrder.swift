import Foundation

/// The choice that was on screen when the person tapped. A tap is an answer to what they saw: if their
/// other phone has turned sharing off since, the tap is older than that, however late it is sent.
nonisolated struct SeenSharingChoice: Codable, Equatable, Sendable {
    /// Stands for "no choice made yet" among the server's versions.
    static let noChoice = "-"

    /// The server's version of the choice. Nil when this phone doesn't know it.
    var version: String?
    /// The choice was this phone's own and still waited in the outbox, so its version was not known yet.
    var waitingOperationID: UUID?
    let tappedAt: Date

    /// The version as the server writes it.
    var knownChoice: String? { version == Self.noChoice ? nil : version }
}

/// Decides whether a queued sharing choice still counts when it is about to be sent.
nonisolated struct SharingChoiceOrder {
    struct Current: Equatable, Sendable {
        let choice: ViewerSharingChoice
        /// The server's own text, so it can be sent back unchanged.
        let version: String?
    }

    enum Verdict: Equatable {
        /// The date orders the choice on the server, which refuses one older than its current choice.
        case send(createdAt: Date)
        case keepsCurrent
    }

    let submitted: ViewerSharingChoice
    let seen: SeenSharingChoice?
    let queuedAt: Date

    /// The current choice is the one the person saw, or this phone's own choice right before this one.
    func follows(_ current: Current) -> Bool {
        seen?.version.map { $0 == (current.version ?? SeenSharingChoice.noChoice) } ?? false
    }

    /// False when another phone's choice may have come in between, so that nothing can build on this one.
    func isInOrder(after current: Current) -> Bool {
        submitted.pausedUntil == nil || follows(current) || (seen?.version == nil && seen?.waitingOperationID == nil)
    }

    func verdict(against current: Current, now: Date) -> Verdict {
        // Taking consent back always goes through.
        guard submitted.isEnabled else { return .send(createdAt: queuedAt) }
        if current.version != nil, submitted == current.choice { return .keepsCurrent }
        return submitted.pausedUntil == nil
            ? sharing(against: current) : pause(until: submitted.pausedUntil ?? now, against: current, now: now)
    }

    /// Turning on, or ending a pause: someone sees more, so any doubt leaves the server as it is.
    private func sharing(against current: Current) -> Verdict {
        guard current.version != nil else { return .send(createdAt: tappedAt) }
        if follows(current) { return .send(createdAt: after(current)) }
        // The phone didn't know the version, as in the first minutes after an update. The dates decide.
        if let seen, seen.version == nil, seen.waitingOperationID == nil { return .send(createdAt: tappedAt) }
        return .keepsCurrent
    }

    /// A pause hides, so it gets through in doubt. It must never turn sharing back on: when it ends,
    /// the phone would share again.
    private func pause(until end: Date, against current: Current, now: Date) -> Verdict {
        guard current.choice.isEnabled, end > now else { return .keepsCurrent }
        if follows(current) { return .send(createdAt: after(current)) }
        guard seen?.waitingOperationID != nil else { return .send(createdAt: tappedAt) }
        // The choice this one was based on didn't count, so another phone may have paused for longer.
        if let other = current.choice.pausedUntil, other >= end { return .keepsCurrent }
        return .send(createdAt: after(current))
    }

    private var tappedAt: Date { seen?.tappedAt ?? queuedAt }

    /// Later than the choice it follows, also when that one reached the server after this tap.
    private func after(_ current: Current) -> Date {
        guard let previous = current.version.flatMap(PaeoniaConvexClient.parseISO8601) else { return tappedAt }
        return max(tappedAt, previous.addingTimeInterval(0.001))
    }
}

/// The person's own choice as the server has it now.
nonisolated struct ServerSharingChoice: Decodable {
    let coupleID: UUID
    let isEnabled: Bool
    let pausedUntil: Date?
    let choiceAt: String?
    let deviceStateAt: String?

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case isEnabled = "is_enabled"
        case pausedUntil = "paused_until"
        case choiceAt = "choice_at"
        case deviceStateAt = "device_state_at"
    }

    var forOrder: SharingChoiceOrder.Current {
        SharingChoiceOrder.Current(
            choice: ViewerSharingChoice(isEnabled: isEnabled, pausedUntil: pausedUntil), version: choiceAt
        )
    }

    /// The same answer the server gives for a choice that no longer counts.
    /// One that equals it, such as a choice whose answer was lost, counts as the person's newest.
    func answer(
        to userID: UUID, submitted: ViewerSharingChoice
    ) -> LocationSharingPreferenceUpdateResponse {
        LocationSharingPreferenceUpdateResponse(
            coupleID: coupleID, userID: userID, isEnabled: isEnabled, enabledAt: nil, disabledAt: nil,
            pausedUntil: pausedUntil, choiceAt: choiceAt, updatedAt: Date(),
            followsExpectedChoice: forOrder.choice == submitted
        )
    }
}
