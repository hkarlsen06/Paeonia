import SwiftUI

/// The couple's settings, or what the partner picked, before the first game.
struct GamesIntroSheet: View {
    @Bindable var viewModel: GamesViewModel

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    var body: some View {
        ZStack {
            content.transition(.opacity)
        }
        .animation(PaeoniaMotion.stateChange, value: step)
    }

    private enum Step { case setup, partnerPicked }

    private var step: Step? {
        switch viewModel.introStep {
        case .setup: .setup
        case .partnerPicked: .partnerPicked
        case nil: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch viewModel.introStep {
        case .setup:
            settingsStep {
                GamesSetupView(viewModel: viewModel)
            }
        case let .partnerPicked(settings):
            settingsStep {
                GamesPartnerPickedView(viewModel: viewModel, settings: settings)
            }
        case nil:
            EmptyView()
        }
    }

    /// The sheet covers the app's banner, so it mounts its own copy for a
    /// failed save.
    private func settingsStep(@ViewBuilder content: () -> some View) -> some View {
        NavigationStack {
            content()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Text(.commonCancel)
                        }
                        .disabled(viewModel.isSavingSettings)
                        .accessibilityIdentifier("games.intro.cancel")
                        .tint(.paeoniaTextPrimary)
                    }
                }
        }
        .paeoniaBanner(bannerCenter)
        .presentationBackground(.paeoniaBackgroundPrimary)
        .interactiveDismissDisabled(viewModel.isSavingSettings)
    }
}
