import Foundation

nonisolated enum PartnerCheckRole {
    case scan, show, reconnect, settings

    static func suggested(for state: EncryptionAccessState, comparison: PartnerComparison, joined: Bool?) -> Self {
        if comparison.canRedisplayProposal { return .reconnect }
        if state.needsOnlyTheirCode || state.waitingForInviteProposal { return .scan }
        if state.waitingForTypedReply { return .show }
        guard let joined else { return .reconnect }
        return joined ? .show : .scan
    }
}

/// The visible QR and its response belong to a single visit to this screen.
/// Only a person tapping Confirm can hand an authorization to the coordinator.
nonisolated struct PartnerCheckJourney {
    enum Page { case options, readyToScan, showing, scanned, witnessed, call, mismatch, expired, checked }

    private(set) var page = Page.options
    private(set) var displayedQR: String?
    private(set) var confirmation: PartnerConfirmation?
    private(set) var deadline: Date?
    private(set) var reading: Bool?

    mutating func reset(to page: Page = .options) {
        self = Self()
        self.page = page
    }

    mutating func show(_ comparison: PartnerComparison) {
        reset(to: .showing)
        let now = Date.now
        displayedQR = comparison.makeQR(now: now)
        deadline = now.addingTimeInterval(PartnerScan.lifetime)
    }

    /// A change of method can guide a person who is still choosing. Once
    /// there's a result, only that person can act on it or go back.
    mutating func follow(_ choice: PartnerCheckChoice, comparison: PartnerComparison, scanning: Bool = false) {
        // Both people can choose complementary actions before either update
        // arrives. Keep an already open scanner alive in that case.
        if scanning, choice == .scan { return }
        switch page {
        case .options, .readyToScan, .showing, .call: break
        case .scanned, .witnessed, .mismatch, .expired, .checked: return
        }
        switch choice {
        case .read, .listen:
            reset(to: .call)
            reading = choice == .read
        case .show:
            if page != .showing { show(comparison) }
        case .scan:
            reset(to: .readyToScan)
        }
    }

    /// Opens the call page and returns the choice that guides the partner's phone.
    mutating func call(
        as role: PartnerCheckRole, hasProposal: Bool, comparison: PartnerComparison
    ) -> PartnerCheckChoice {
        reset(to: .call)
        return reads(as: role, hasProposal: hasProposal, comparison: comparison) ? .read : .listen
    }

    /// While pairing, a proposal decides who confirms first. A repeat check in
    /// Settings changes nothing, so there the partner's choice decides.
    func reads(as role: PartnerCheckRole, hasProposal: Bool, comparison: PartnerComparison) -> Bool {
        if role != .settings, hasProposal || comparison.canRedisplayProposal { return false }
        if let reading { return reading }
        return role == .show || (role == .reconnect && !comparison.scope.scansByDefault)
    }

    mutating func scanned(_ payload: String, in comparison: PartnerComparison) {
        guard page == .options || page == .readyToScan else { return }
        guard let scan = comparison.scan(payload) else {
            reset(to: .expired)
            return
        }
        reset(to: .scanned)
        confirmation = scan
        deadline = scan.expiration
    }

    mutating func updated(from old: PartnerComparison, to new: PartnerComparison) {
        guard old != new else { return }
        guard old.scope == new.scope else {
            reset()
            return
        }
        // The partner who reads first can now confirm the same groups.
        if page == .call, old.safetyCode == new.safetyCode { return }
        guard page == .showing, let displayedQR, let reply = new.reply(to: displayedQR) else {
            reset()
            return
        }
        reset(to: .witnessed)
        confirmation = reply
        deadline = reply.expiration
    }
}
