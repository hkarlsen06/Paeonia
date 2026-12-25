import SwiftUI

/// Why Home has no map, in the map card's words, and the one thing to do about it.
struct HomeMapNotice {
    /// Which situation this is, so a "Not now" covers only this one.
    var id = ""
    let title: LocalizedStringResource?
    let message: LocalizedStringResource?
    let systemImage: String
    var actionTitle: LocalizedStringResource?
    var actionSystemImage: String?
    var action: Action?
    /// The action is under way, so its button shows a spinner in place of its icon. A second
    /// tap meanwhile does nothing (`LocationMapViewModel.promptForCurrentLocation`).
    var actionIsBusy = false
    var showsProgress = false

    enum Action {
        case promptCurrentLocation(() -> Void)
        case openSettings
        case askPartner(() -> Void)
    }

    /// Nil while the map loads, so nothing flashes before it arrives.
    init?(state: CoupleMapState, partnerName: String, onPromptCurrentLocation: @escaping () -> Void) {
        self.init(matching: state, partnerName: partnerName, onPromptCurrentLocation: onPromptCurrentLocation)
        id = Self.id(for: state)
    }

    /// Adds "Ask for location" while the partner has sharing off, or says that it was asked.
    func asking(_ offer: LocationAskModel.Offer?, partnerName: String, onAsk: @escaping () -> Void) -> Self {
        guard let offer else { return self }
        if offer == .asked {
            var asked = Self(title: title, message: .homeMapAskLocationAsked(partnerName), systemImage: systemImage)
            asked.id = id
            return asked
        }
        var notice = self
        notice.actionTitle = .homeMapAskLocationButton
        notice.actionSystemImage = "location.fill"
        notice.action = .askPartner(onAsk)
        notice.actionIsBusy = offer == .sending
        return notice
    }

    // swiftlint:disable:next cyclomatic_complexity
    static func id(for state: CoupleMapState) -> String {
        switch state {
        case .loading: "loading"
        // The same prompt, so "Not now" hides both.
        case .currentUnknown, .startingToShare: "currentUnknown"
        case .locatingCurrent: "locatingCurrent"
        case .currentLocationMissing: "currentLocationMissing"
        case .sharingPaused: "sharingPaused"
        case .locationAccessOff: "locationAccessOff"
        case .locationUpdatesStopped: "locationUpdatesStopped"
        case .removingLocation: "removingLocation"
        case .waitingForPartnerLocation: "waitingForPartnerLocation"
        case let .partnerUnknown(reason): "partnerUnknown.\(reason)"
        case .ready: "ready"
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private init?(matching state: CoupleMapState, partnerName: String, onPromptCurrentLocation: @escaping () -> Void) {
        switch state {
        case .loading, .ready:
            return nil
        case .currentUnknown, .startingToShare:
            self.init(
                title: nil,
                message: .homeMapCurrentUnknownMessage,
                systemImage: "location.slash.fill",
                actionTitle: .homeMapCurrentUnknownButton,
                actionSystemImage: "location.fill",
                action: .promptCurrentLocation(onPromptCurrentLocation)
            )
            actionIsBusy = state == .startingToShare
        case .locatingCurrent:
            self.init(
                title: .homeMapLocatingTitle,
                message: nil,
                systemImage: "location.fill",
                showsProgress: true
            )
        case .currentLocationMissing:
            self.init(
                title: .homeMapCurrentMissingTitle,
                message: .homeMapCurrentMissingMessage,
                systemImage: "location.slash.fill",
                actionTitle: .homeMapCurrentMissingButton,
                actionSystemImage: "arrow.clockwise",
                action: .promptCurrentLocation(onPromptCurrentLocation)
            )
        case let .sharingPaused(until):
            self.init(
                title: .homeMapPausedTitle,
                message: .homeMapPausedMessage(LocationPauseEndText.text(for: until)),
                systemImage: "pause.circle.fill",
                actionTitle: .homeMapPausedButton,
                actionSystemImage: "play.fill",
                action: .promptCurrentLocation(onPromptCurrentLocation)
            )
        case .removingLocation:
            self.init(title: nil, message: .settingsLocationRemovalPending, systemImage: "location.slash.fill")
        case .locationUpdatesStopped, .locationAccessOff:
            self.init(
                title: .homeMapAccessOffTitle,
                message: state == .locationUpdatesStopped
                    ? .homeMapUpdatesStopped(partnerName)
                    : .homeMapAccessOffMessage(partnerName),
                systemImage: "location.slash.fill",
                actionTitle: .commonOpenSettings,
                actionSystemImage: "gear",
                action: .openSettings
            )
        case .waitingForPartnerLocation:
            self.init(
                title: .homeMapPartnerWaitingTitle(partnerName),
                message: .homeMapPartnerWaitingMessage(partnerName),
                systemImage: "location.fill"
            )
        case .partnerUnknown(.relationshipEnded):
            self.init(
                title: .homeMapRelationshipEndedTitle,
                message: .homeMapRelationshipEndedMessage,
                systemImage: "location.slash.fill"
            )
        case .partnerUnknown(.unknown):
            self.init(title: .homeMapUnavailableTitle, message: .homeMapUnavailableMessage, systemImage: "map")
        case .partnerUnknown:
            self.init(
                title: .homeMapPartnerUnknownTitle(partnerName),
                message: .homeMapPartnerUnknownMessage(partnerName),
                systemImage: "location.slash.fill"
            )
        }
    }

    private init(
        title: LocalizedStringResource?,
        message: LocalizedStringResource?,
        systemImage: String,
        actionTitle: LocalizedStringResource? = nil,
        actionSystemImage: String? = nil,
        action: Action? = nil,
        showsProgress: Bool = false
    ) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.actionSystemImage = actionSystemImage
        self.action = action
        self.showsProgress = showsProgress
    }
}

/// The notice centered on the page: an icon, the title, the explanation, and a small
/// button or a spinner.
struct HomeMapNoticeView: View {
    let notice: HomeMapNotice
    let onDismiss: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: notice.systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)
            if let title = notice.title {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
            }
            if let message = notice.message {
                Text(message)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: 300)
            }
            actionOrProgress
            Button(action: onDismiss) {
                Text(.gamesHubNotNow)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(minHeight: 44)
                    .padding(.horizontal, PaeoniaSpacing.space16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var actionOrProgress: some View {
        if notice.showsProgress {
            ProgressView()
                .tint(.paeoniaAccentPrimary)
                .padding(.top, PaeoniaSpacing.space4)
        } else if let title = notice.actionTitle, let action = notice.action {
            Button {
                perform(action)
            } label: {
                Label {
                    Text(title)
                } icon: {
                    if let image = notice.actionSystemImage {
                        BusyIcon(systemName: image, isBusy: notice.actionIsBusy)
                    }
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextInverse)
                .padding(.horizontal, PaeoniaSpacing.space16)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .background(.paeoniaAccentPrimary, in: Capsule())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityValue(busyValue(action))
            .padding(.top, PaeoniaSpacing.space8)
        }
    }

    private func busyValue(_ action: HomeMapNotice.Action) -> Text {
        guard notice.actionIsBusy, case .promptCurrentLocation = action else { return Text(verbatim: "") }
        return Text(.homeMapLocatingTitle)
    }

    private func perform(_ action: HomeMapNotice.Action) {
        switch action {
        case let .promptCurrentLocation(prompt):
            prompt()
        case let .askPartner(ask):
            ask()
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        }
    }
}

/// A button's icon, or a spinner in its place while the button's action runs. The icon keeps
/// its room, so the button does not change size.
struct BusyIcon: View {
    let systemName: String
    let isBusy: Bool

    var body: some View {
        Image(systemName: systemName)
            .opacity(isBusy ? 0 : 1)
            .overlay {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.paeoniaTextInverse)
                }
            }
            .accessibilityHidden(true)
    }
}
