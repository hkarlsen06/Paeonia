import SwiftUI
import UIKit

/// "Share my location", the switch in the You tab's Relationship section. Its more button
/// holds the rest of location sharing: what the switch does, sharing while Paeonia is closed,
/// the pause, and what to do while iOS holds back location access.
struct LocationSharingRow: View {
    let viewModel: LocationMapViewModel
    /// Names the partner in the copy instead of saying "your partner".
    let partnerName: String

    var body: some View {
        SettingsToggleRow(
            title: .settingsLocationSharingTitle,
            systemImage: "location.fill",
            isOn: Binding(
                get: { viewModel.sharingEnabled },
                set: { newValue in Task { await viewModel.setSharingEnabled(newValue) } }
            ),
            isLoaded: viewModel.isSharingLoaded,
            isSaving: viewModel.isUpdatingSharing,
            status: status,
            detailKind: .moreSettings
        ) {
            LocationSharingDetails(viewModel: viewModel, partnerName: partnerName)
        }
    }

    private var status: Text? {
        guard viewModel.isSharingLoaded else { return nil }
        if !viewModel.sharingEnabled {
            switch viewModel.locationRemoval {
            case .pending: return Text(.settingsLocationRemovalPending)
            case .confirmed: return Text(.settingsLocationRemovalConfirmed)
            case nil: return nil
            }
        }
        if viewModel.authorizationState == .denied {
            return Text(.settingsLocationAccessOffMessage(partnerName))
        }
        if viewModel.isSharingPaused, let end = viewModel.pausedUntil {
            return Text(.settingsLocationPauseStatus(LocationPauseEndText.text(for: end)))
        }
        return nil
    }
}

/// What the more button after "Share my location" opens.
private struct LocationSharingDetails: View {
    let viewModel: LocationMapViewModel
    let partnerName: String
    var updates: LocationUpdateController = .shared

    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            Text(.settingsLocationSharingSubtitle)

            if !viewModel.sharingEnabled, let removal = viewModel.locationRemoval {
                Text(removal == .pending ? .settingsLocationRemovalPending : .settingsLocationRemovalConfirmed)
            } else if viewModel.authorizationState == .denied {
                if viewModel.sharingEnabled {
                    Text(.settingsLocationAccessOffMessage(partnerName))
                    Button {
                        Task { await viewModel.setSharingEnabled(false) }
                    } label: {
                        Text(.settingsLocationRemove)
                    }
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .disabled(viewModel.isUpdatingSharing)
                }
                note(message: .homeMapAccessOffMessage(partnerName))
            } else if viewModel.sharingEnabled {
                whileClosed
                pause
            }
        }
        // Rows that follow a switch or a pause glide in and out with it.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.isSharingPaused)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: updates.prefersUpdatesWhileClosed)
    }

    /// Off by default. It needs iOS location access set to Always, so the note says how to
    /// get there.
    @ViewBuilder
    private var whileClosed: some View {
        Toggle(isOn: Binding(
            get: { updates.prefersUpdatesWhileClosed },
            set: { updates.setUpdatesWhileClosed($0) }
        )) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(.settingsLocationWhileClosedTitle)
                Text(.settingsLocationWhileClosedSubtitle(partnerName))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .disabled(viewModel.isUpdatingSharing)

        if updates.prefersUpdatesWhileClosed, !updates.updatesWhileClosedActive {
            note(message: .settingsLocationWhileClosedNeedsAlwaysMessage)
        }
    }

    /// Pause sharing for a while, or end a pause. A pause is not an off switch. Sharing stays
    /// on and starts again by itself, so the text under it says what the pause hides.
    private var pause: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if viewModel.isSharingPaused {
                Button {
                    Task { await viewModel.resumeSharing() }
                } label: {
                    Label { Text(.settingsLocationPauseResume) } icon: { Image(systemName: "play.fill") }
                }
            } else {
                Menu {
                    LocationPauseChoices { end in
                        Task { await viewModel.pauseSharing(until: end) }
                    }
                } label: {
                    Label { Text(.settingsLocationPauseButton) } icon: { Image(systemName: "pause.circle") }
                }
            }
            Text(.settingsLocationPauseFooter(partnerName))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .foregroundStyle(.paeoniaAccentPrimary)
        .disabled(viewModel.isUpdatingSharing)
    }

    private func note(message: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(message)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                Text(.commonOpenSettings)
                    .foregroundStyle(.paeoniaAccentPrimary)
            }
        }
    }
}
