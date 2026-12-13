import Foundation

extension PrivacyRequestKind {
    var title: LocalizedStringResource {
        switch self {
        case .correction:
            .privacySafetyCorrectionTitle
        }
    }

    var description: LocalizedStringResource {
        switch self {
        case .correction:
            .privacySafetyCorrectionDescription
        }
    }

    var actionTitle: LocalizedStringResource {
        switch self {
        case .correction:
            .privacySafetyCorrectionAction
        }
    }
}

extension PrivacyRequestStatus {
    var title: LocalizedStringResource {
        switch self {
        case .submitted:
            .privacySafetyStatusSubmitted
        case .verifying:
            .privacySafetyStatusVerifying
        case .processing:
            .privacySafetyStatusProcessing
        case .completed:
            .privacySafetyStatusCompleted
        case .rejected:
            .privacySafetyStatusRejected
        case .cancelled:
            .privacySafetyStatusCancelled
        }
    }
}

extension PrivacyReportReason {
    var title: LocalizedStringResource {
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

extension PrivacyReportTarget {
    /// Identify the selected item without putting its contents on the form or in the alert.
    var summary: String {
        let title: LocalizedStringResource
        let sentAt: Date?
        switch self {
        case .conduct:
            return String(localized: .reportTargetConduct)
        case let .dailyAnswer(_, date, _):
            title = .reportTargetAnswer
            sentAt = date
        case let .threadMessage(_, date, _):
            title = .reportTargetMessage
            sentAt = date
        case let .letter(_, date, _):
            title = .reportTargetLetter
            sentAt = date
        case let .mediaAsset(_, date):
            title = .reportTargetPhoto
            sentAt = date
        }
        let name = String(localized: title)
        guard let sentAt else { return name }
        return "\(name) · \(sentAt.formatted(date: .abbreviated, time: .shortened))"
    }

    var evidence: LocalizedStringResource {
        switch self {
        case .conduct:
            .reportEvidenceConduct
        case .mediaAsset:
            .reportEvidencePhoto
        case let .dailyAnswer(_, _, hasMedia), let .threadMessage(_, _, hasMedia), let .letter(_, _, hasMedia):
            hasMedia ? .reportEvidenceAttachments : .reportEvidenceText
        }
    }
}
