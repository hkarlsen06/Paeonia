import Foundation

nonisolated enum PaywallFeature: CaseIterable, Sendable {
    case oneSubscription
    case drawings
    case questions
    case memories
    case milestones

    var systemImage: String {
        switch self {
        case .oneSubscription: "person.2.fill"
        case .drawings: "scribble.variable"
        case .questions: "bubble.left.and.bubble.right.fill"
        case .memories: "photo.on.rectangle.angled"
        case .milestones: "calendar.badge.clock"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .oneSubscription: .paywallFeatureOneSubscription
        case .drawings: .welcomeFeatureDrawingTitle
        case .questions: .welcomeFeatureQuestionsTitle
        case .memories: .welcomeFeatureMemoriesTitle
        case .milestones: .welcomeFeatureMilestonesTitle
        }
    }
}
