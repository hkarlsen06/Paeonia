import Foundation
import Observation

/// The user's reactions that the server has not confirmed yet. Every place that takes a
/// reaction owns one: the question chat and `ReactionStore`, which serves everything else.
///
/// A change shows at once. If the server turns it down, the earlier reaction comes back and
/// the caller gets the failure, to say so. The saved reactions stay with the caller, because
/// the chat reads them with its messages and the other places read them from the feed.
@Observable
final class ReactionEditor {
    /// A reaction the user just chose and the server has not confirmed. A nil emoji means the
    /// user took their reaction back.
    struct Pending: Equatable {
        let emoji: String?
        /// Tells this change apart from a later one on the same thing.
        let id = UUID()
        /// False while an earlier change on the same thing is still going out.
        fileprivate(set) var isSent = false
    }

    private(set) var pending: [ReactionTarget: Pending] = [:]

    @ObservationIgnored private let gateway: any ReactionGateway
    @ObservationIgnored private let palette: ReactionPalette
    /// Serializes writes per target so rapid taps on a jittery network reach the server in order.
    @ObservationIgnored private var inFlightByTarget: [ReactionTarget: Task<Void, Never>] = [:]

    init(gateway: any ReactionGateway = LiveReactionGateway(), palette: ReactionPalette = .shared) {
        self.gateway = gateway
        self.palette = palette
    }

    /// Returns once every change so far has reached the server or been turned down.
    func finishSending() async {
        for change in inFlightByTarget.values { await change.value }
    }

    /// `saved` with the user's unconfirmed change in place of their saved reaction.
    func reactions(on target: ReactionTarget, saved: [EmojiReaction], userID: UUID?) -> [EmojiReaction] {
        guard let userID, let pending = pending[target] else { return saved }
        var list = saved.filter { $0.userID != userID }
        if let emoji = pending.emoji { list.append(EmojiReaction(userID: userID, emoji: emoji)) }
        return list
    }

    /// The user's own reaction, counting what they just chose.
    func ownReaction(on target: ReactionTarget, saved: [EmojiReaction], userID: UUID?) -> String? {
        if let pending = pending[target] { return pending.emoji }
        return saved.first { $0.userID == userID }?.emoji
    }

    /// Puts `emoji` on `target`. Choosing the reaction already there takes it back. Returns nil
    /// when the server took it, otherwise the failure, and the earlier reaction shows again.
    /// A chosen emoji moves to the front of the reaction row.
    func toggle(
        _ emoji: String,
        on target: ReactionTarget,
        saved: [EmojiReaction],
        userID: UUID?
    ) async -> PaeoniaFailure? {
        await toggle(emoji, on: target, saved: saved, userID: userID) { [gateway] next in
            try await gateway.setReaction(next, on: target)
        }
    }

    /// Like `toggle`, with the caller sending the change, as the question chat does.
    func toggle(
        _ emoji: String,
        on target: ReactionTarget,
        saved: [EmojiReaction],
        userID: UUID?,
        send: @escaping (String?) async throws -> Void
    ) async -> PaeoniaFailure? {
        let next = ownReaction(on: target, saved: saved, userID: userID) == emoji ? nil : emoji
        let change = Pending(emoji: next)
        pending[target] = change
        PaeoniaHaptics.selection()
        if let next { palette.recordSelection(next) }
        let previous = inFlightByTarget[target]
        var failure: PaeoniaFailure?
        let task = Task { @MainActor in
            await previous?.value
            // Skip superseded taps: only the latest pending choice for this target needs to go out.
            guard pending[target]?.id == change.id else { return }
            pending[target]?.isSent = true
            do {
                try await send(next)
            } catch {
                if pending[target]?.id == change.id { pending[target] = nil }
                failure = PaeoniaFailure(error)
            }
        }
        inFlightByTarget[target] = task
        await task.value
        if inFlightByTarget[target] == task {
            inFlightByTarget[target] = nil
        }
        return failure
    }

    /// Forgets the changes the saved reactions now show, once a read brings them. `saved`
    /// returns the saved reactions on a target. A change that has not gone out yet stays, because
    /// a match then only shows the reaction from before it, and forgetting it would never send it.
    func settle(userID: UUID?, saved: (ReactionTarget) -> [EmojiReaction]) {
        for (target, change) in pending where change.isSent {
            let own = saved(target).first { $0.userID == userID }?.emoji
            if own == change.emoji { pending[target] = nil }
        }
    }

    /// Forgets everything, for sign-out and a new account.
    func reset() {
        pending = [:]
    }
}
