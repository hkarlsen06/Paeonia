import SwiftUI

/// The access snapshot still identifies a former partner until the reporting window closes.
/// The report service checks membership and the deadline again at submission.
nonisolated struct ReportablePartner: Hashable, Sendable {
    let id: UUID
    let name: String
    let isFormer: Bool
}

nonisolated extension ReportablePartner {
    init?(_ relationship: RemoteRelationshipState?, now: Date = .now) {
        guard let relationship, let partnerID = relationship.partnerUserID else { return nil }
        switch (relationship.relationshipStatus, relationship.memberStatus) {
        case (.active, .active):
            isFormer = false
        case (.ended, .endedNoticePending), (.ended, .endedNoticeSeen), (.ended, .left):
            guard let deadline = relationship.deleteAfter, now < deadline else { return nil }
            isFormer = true
        default:
            return nil
        }
        id = partnerID
        name = relationship.partnerName.display
            ?? String(localized: isFormer ? .reportFormerFallback : .paywallPairedPartnerFallback)
    }
}

/// The paywall and ended notice have no navigation stack and cover the root banner with a sheet.
struct PartnerSafetyButton: View {
    let partner: ReportablePartner
    let service: (any PrivacySafetyServicing)?
    let onReported: () -> Void

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var isReporting = false

    var body: some View {
        Button {
            isReporting = true
        } label: {
            Label(.privacySafetyReportOrBlock, systemImage: "shield")
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .accessibilityIdentifier("safety.report")
        .sheet(isPresented: $isReporting) {
            NavigationStack {
                ReportAndLeaveView(
                    partnerUserID: partner.id,
                    partnerName: partner.name,
                    isFormerPartner: partner.isFormer,
                    chatsAreLocked: true,
                    onClose: { isReporting = false },
                    service: service
                ) {
                    isReporting = false
                    onReported()
                }
            }
            .paeoniaBanner(bannerCenter)
            .presentationBackground(.paeoniaBackgroundPrimary)
        }
        .id(partner)
    }
}
