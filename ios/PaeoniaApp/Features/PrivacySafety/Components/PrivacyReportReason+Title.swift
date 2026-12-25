import Foundation

extension PrivacyReportReason {
    package var title: LocalizedStringResource {
        switch self {
        case .harassment:
            .reportAndLeaveReasonHarassment
        case .abuse:
            .reportAndLeaveReasonAbuse
        case .threat:
            .reportAndLeaveReasonThreat
        case .sexualContent:
            .reportAndLeaveReasonSexualContent
        case .hate:
            .reportAndLeaveReasonHate
        case .privacy:
            .reportAndLeaveReasonPrivacy
        case .impersonation:
            .reportAndLeaveReasonImpersonation
        case .selfHarm:
            .reportAndLeaveReasonSelfHarm
        case .spam:
            .reportAndLeaveReasonSpam
        case .other:
            .reportAndLeaveReasonOther
        }
    }
}
