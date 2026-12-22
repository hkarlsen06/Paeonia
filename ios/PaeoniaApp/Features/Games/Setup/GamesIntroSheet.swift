import SwiftUI

/// The steps before this person's first game, in one sheet: the couple's
/// settings, or what the partner picked, and before a first board game the mark
/// on their pieces. The game opens when the sheet closes after the mark step.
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

    private enum Step { case setup, partnerPicked, mark }

    private var step: Step? {
        switch viewModel.introStep {
        case .setup: .setup
        case .partnerPicked: .partnerPicked
        case .mark: .mark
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
        case let .mark(model):
            BoardMarkEditorView(model: model, isBeforeFirstGame: true)
                .analyticsScreen("mark_editor")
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
