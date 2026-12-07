import SwiftUI

extension RootView {
    var paywallArrivalInput: PaywallArrivalInput {
        PaywallArrivalInput(
            route: paywallArrivalRoute,
            allowsMotion: !isLaunchExperienceActive && !reduceMotion && !voiceOverEnabled,
            isInBackground: scenePhase == .background
        )
    }

    private var paywallArrivalRoute: PaywallArrivalRoute {
        switch framedScreen {
        case .inviterSetup: .setup
        case .paywall where viewModel.state == .limitedAuthenticated: .paywall
        default: .elsewhere
        }
    }
}
