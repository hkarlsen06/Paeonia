import Foundation

nonisolated enum PartnerCheckRole {
    case scan, show, reconnect, settings

    static func suggested(for state: EncryptionAccessState, comparison: PartnerComparison, joined: Bool?) -> Self {
        if comparison.canRedisplayProposal { return .reconnect }
        if state.needsOnlyTheirCode || state.waitingForInviteProposal { return .scan }
        guard let joined else { return .reconnect }
        return joined ? .show : .scan
    }
}

/// The visible QR and its response belong to a single visit to this screen.
/// Only a person tapping Confirm can hand an authorization to the coordinator.
nonisolated struct PartnerCheckJourney {
    enum Page { case options, showing, scanned, witnessed, call, mismatch, expired, checked }

    private(set) var page = Page.options
    private(set) var displayedQR: String?
    private(set) var confirmation: PartnerConfirmation?
    private(set) var deadline: Date?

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

    mutating func scanned(_ payload: String, in comparison: PartnerComparison) {
        guard page == .options else { return }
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
