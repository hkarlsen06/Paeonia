import SwiftUI

/// The first game a couple opens: how they play and in which language. The
/// partner who arrives later skips this and sees `GamesPartnerPickedView`.
struct GamesSetupView: View {
    @Bindable var viewModel: GamesViewModel

    var body: some View {
        GamesIntroPage(
            symbol: "gamecontroller.fill",
            title: .gamesSetupTitle,
            nextTitle: .gamesSetupContinue,
            identifier: "games.setup",
            next: viewModel.finishSetup
        ) {
            GameSettingsOptions(playStyle: $viewModel.draftPlayStyle, language: $viewModel.draftLanguage)
        }
    }
}

/// A partner can keep or change the other person's choices before the mark editor opens.
struct GamesPartnerPickedView: View {
    let viewModel: GamesViewModel
    let settings: RemoteGameSettings

    var body: some View {
        GamesIntroPage(
            symbol: "heart.fill",
            title: .gamesPartnerPickedTitle(viewModel.partnerName),
            nextTitle: .gamesPartnerPickedContinue,
            identifier: "games.partnerPicked",
            next: viewModel.acknowledgePartnerPicked,
            change: viewModel.changePartnerPicked
        ) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                summaryRow(title: .gamesSetupPlayStyleTitle, value: settings.playStyle.title)
                summaryRow(title: .gamesSetupLanguageTitle, value: settings.language.title)
            }
            .paeoniaMarginOffset()
        }
    }

    private func summaryRow(title: LocalizedStringResource, value: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Text(title)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
            Text(value)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PaeoniaSpacing.cardContentPadding)
        .fixedSize(horizontal: false, vertical: true)
        .gameRowSurface(
            fill: .paeoniaSurfaceSecondary, border: .paeoniaBorder, borderWidth: PaeoniaRadius.strokeHairline
        )
        .accessibilityElement(children: .combine)
    }
}

/// Both settings steps share a header and keep their actions available while the next step loads.
private struct GamesIntroPage<Content: View>: View {
    let symbol: String
    let title: LocalizedStringResource
    let nextTitle: LocalizedStringResource
    let identifier: String
    let next: () async -> Void
    var change: (() -> Void)?
    @ViewBuilder let content: Content

    @State private var isContinuing = false
    @ScaledMetric(relativeTo: .title) private var badgeSize: CGFloat = 52

    var body: some View {
        GameFocusedLayout(barBackground: .paeoniaBackgroundPrimary, fadesUnderTopBar: false) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                header
                content.disabled(isContinuing)
            }
            .padding(.vertical, PaeoniaSpacing.space8)
        } bottom: {
            Button {
                guard !isContinuing else { return }
                PaeoniaHaptics.gameContinued()
                isContinuing = true
                Task {
                    await next()
                    isContinuing = false
                }
            } label: {
                Text(nextTitle)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isContinuing))
            .paeoniaMarginOffset()
            .disabled(isContinuing)
            .accessibilityIdentifier("\(identifier).continue")
            if let change {
                Button(action: change) { Text(.gamesPartnerPickedChange) }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .paeoniaMarginOffset()
                    .disabled(isContinuing)
            }
        }
        .background(.paeoniaBackgroundPrimary)
        .navigationTitle(Text(.mainTabGames))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier(identifier)
    }

    private var header: some View {
        let diameter = min(badgeSize, 72)
        let badge = Image(systemName: symbol)
            .font(.system(size: diameter * 0.42, weight: .semibold))
            .foregroundStyle(.paeoniaTextInverse)
            .frame(width: diameter, height: diameter)
            .background(.paeoniaOrnament, in: Circle())
            .accessibilityHidden(true)
        let heading = Text(title)
            .font(PaeoniaTypography.collectionHeroTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space12) {
                    badge
                    heading.fixedSize()
                }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    badge
                    heading
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                Image(systemName: "phone.fill")
                    .foregroundStyle(.paeoniaOrnament)
                    .accessibilityHidden(true)
                Text(.gamesSetupCallTipTitle)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(PaeoniaTypography.body)
        }
    }
}

/// Changing the play style or the language after setup. The last change wins for
/// the couple.
struct GamesSettingsSheet: View {
    let viewModel: GamesViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var playStyle: GamePlayStyle
    @State private var language: GameLanguage

    init(viewModel: GamesViewModel) {
        self.viewModel = viewModel
        _playStyle = State(initialValue: viewModel.draftPlayStyle)
        _language = State(initialValue: viewModel.draftLanguage)
    }

    var body: some View {
        NavigationStack {
            PaeoniaReadableScroll {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                    GameSettingsOptions(playStyle: $playStyle, language: $language)
                        .disabled(viewModel.isSavingSettings)
                    Text(.gamesSettingsLanguageNote)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    GameMarkSettingsRow(viewModel: viewModel)
                        .paeoniaMarginOffset()
                }
                .padding(.top, PaeoniaSpacing.space16)
                .padding(.bottom, PaeoniaSpacing.space24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(.paeoniaBackgroundPrimary)
            .navigationTitle(Text(.gamesSettingsTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
        // The sheet covers the app's banner, so it mounts its own copy for a failed save.
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaBackgroundPrimary)
    }

    private var hasChanges: Bool {
        playStyle != viewModel.settings?.playStyle || language != viewModel.settings?.language
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .cancel) {
                dismiss()
            } label: {
                Text(.commonCancel)
            }
            .tint(.paeoniaTextPrimary)
        }
        ToolbarItem(placement: .confirmationAction) {
            PaeoniaToolbarConfirmation(.gamesSettingsSave, isLoading: viewModel.isSavingSettings) {
                Task {
                    if await viewModel.saveSettings(playStyle: playStyle, language: language) {
                        PaeoniaHaptics.gameContinued()
                        dismiss()
                    }
                }
            }
            .disabled(!hasChanges)
            .accessibilityIdentifier("games.settings.save")
        }
    }
}
