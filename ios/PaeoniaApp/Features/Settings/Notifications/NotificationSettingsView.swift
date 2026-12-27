import SwiftUI
import UIKit

/// Everything Paeonia can tell you about, grouped by who it comes from.
///
/// Each switch saves on its own. A failed save puts the switch back and the You tab
/// shows the banner, so the screen never claims a setting stuck when it did not.
struct NotificationSettingsView: View {
    let viewModel: SettingsViewModel
    /// Names the partner in the copy instead of saying "your partner".
    let partnerName: String

    @Environment(\.openURL) private var openURL
    @Environment(PaeoniaBannerCenter.self) private var banners: PaeoniaBannerCenter?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Group {
                permissionNote

                switch viewModel.notificationLoadState {
                case .failed(let failure):
                    loadFailedNote(failure)
                case .loading, .loaded:
                    partnerNameSection
                    partnerSection
                    remindersSection
                    lockScreenSection
                }
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        // The time picker row glides in and out with the switch. The switch saves in
        // a task, so the animation sits here instead of around the binding's setter.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.questionTime.isEnabled)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.systemNotificationPermission)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.notificationLoadState)
        .paeoniaGroupedList()
        .toggleStyle(.described)
        .navigationTitle(Text(.settingsNotificationsSectionTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.loadNotificationSettings()
        }
        .task {
            await viewModel.observeNotificationSettings()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else {
                return
            }
            Task {
                await viewModel.refreshSystemNotificationStatus()
            }
        }
    }

    @ViewBuilder
    private var permissionNote: some View {
        switch viewModel.systemNotificationPermission {
        case .denied: systemDisabledNote
        case .notAsked: systemNotAskedNote
        case .allowed: EmptyView()
        }
    }

    /// With notifications off in iOS, nothing arrives whatever the switches say.
    private var canChangeSettings: Bool {
        viewModel.isNotificationSettingsLoaded && viewModel.systemNotificationPermission != .denied
    }

    /// On its own, because it changes the words in every notification, locked phone or not.
    private var partnerNameSection: some View {
        Section {
            toggleRow(
                .partnerName,
                title: .settingsNotificationsPartnerNameTitle(partnerName),
                subtitle: .settingsNotificationsPartnerNameSubtitle(partnerName)
            )
        }
    }

    private var partnerSection: some View {
        Section {
            toggleRow(
                .dailyChallenge,
                title: .settingsNotificationsDailyChallengeTitle
            )
            // Covers both the daily "answered too" push and the Topics push.
            toggleRow(
                .partnerAnswered,
                title: .settingsNotificationsPartnerAnsweredTitle,
                subtitle: .settingsNotificationsPartnerAnsweredSubtitle
            )
            // Covers chats on questions and on memories.
            toggleRow(
                .messages,
                title: .dailyChatNotificationsTitle
            )
            toggleRow(
                .widgetUpdates,
                title: .settingsNotificationsWidgetAlertsTitle
            )
            toggleRow(
                .memories,
                title: .settingsNotificationsMemoriesTitle
            )
            lettersRow
            toggleRow(
                .games,
                title: .settingsNotificationsGamesTitle,
                subtitle: .settingsNotificationsGamesSubtitle
            )
        } header: {
            Text(.settingsNotificationsPartnerSectionTitle(partnerName))
        }
    }

    private var lettersRow: some View {
        toggleRow(.letters, title: .settingsNotificationsLettersTitle, subtitle: .settingsNotificationsLettersSubtitle)
    }

    private var remindersSection: some View {
        Section {
            toggleRow(
                .streakReminders,
                title: .settingsNotificationsStreakRemindersTitle
            )
            questionTimeRows
            toggleRow(
                .dateReminders,
                title: .settingsNotificationsDateRemindersTitle,
                subtitle: .settingsNotificationsDateRemindersSubtitle
            )
        } header: {
            Text(.settingsNotificationsRemindersSectionTitle)
        }
    }

    /// Applies only when iOS hides previews on the lock screen. The default keeps everything hidden.
    /// The example follows the switch for the partner's name.
    private var lockScreenSection: some View {
        Section {
            toggleRow(
                .lockScreenDetails,
                title: .settingsNotificationsLockScreenDetailsTitle,
                subtitle: .settingsNotificationsLockScreenDetailsSubtitle(
                    viewModel.isEnabled(.partnerName)
                        ? partnerName : String(localized: .dailyChallengeChoicePartnerFallback)
                )
            )
        } header: {
            Text(.settingsNotificationsLockScreenSectionTitle)
        }
    }

    /// The switch, and the time picker once it is on. The picker shows the time in the
    /// phone's own format. The reminder uses the time zone of the phone used last.
    @ViewBuilder
    private var questionTimeRows: some View {
        Toggle(
            isOn: Binding(
                get: { viewModel.questionTime.isEnabled },
                set: { newValue in
                    banners?.dismiss(for: .notificationSetting(.questionTime))
                    Task { await viewModel.setQuestionTime(isEnabled: newValue) }
                }
            )
        ) {
            Text(.settingsNotificationsQuestionTimeTitle)
            Text(.settingsNotificationsQuestionTimeSubtitle)
        }
        .modifier(PreferenceLoading(isLoaded: viewModel.isNotificationSettingsLoaded))
        .disabled(!canChangeSettings)

        if viewModel.isNotificationSettingsLoaded, viewModel.questionTime.isEnabled {
            DatePicker(
                selection: Binding(
                    get: { viewModel.questionTime.time(on: Date()) },
                    set: { newValue in
                        banners?.dismiss(for: .notificationSetting(.questionTime))
                        Task {
                            await viewModel.setQuestionTime(minutes: QuestionTimeReminder.minutes(of: newValue))
                        }
                    }
                ),
                displayedComponents: .hourAndMinute
            ) {
                Text(.settingsNotificationsQuestionTimeTimeLabel)
            }
            .disabled(!canChangeSettings)
        }
    }

    private func toggleRow(
        _ kind: NotificationPreferenceKind,
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { viewModel.isEnabled(kind) },
                set: { newValue in
                    banners?.dismiss(for: .notificationSetting(.preference(kind)))
                    Task { await viewModel.setNotificationPreference(kind, enabled: newValue) }
                }
            )
        ) {
            Text(title)
            if let subtitle { Text(subtitle) }
        }
        .modifier(PreferenceLoading(
            isLoaded: viewModel.isNotificationSettingsLoaded, announces: kind == .dailyChallenge
        ))
        .disabled(!canChangeSettings)
    }
}

/// Measure the real, localized label and subtitle even while loading. A hidden
/// switch cannot show the wrong value or read a default aloud.
private struct PreferenceLoading: ViewModifier {
    let isLoaded: Bool
    var announces = false

    func body(content: Content) -> some View {
        content
            .opacity(isLoaded ? 1 : 0)
            .accessibilityHidden(!isLoaded)
            .overlay {
                if !isLoaded {
                    PaeoniaLoadingState {
                        HStack(spacing: PaeoniaSpacing.space16) {
                            PaeoniaSkeletonLine(width: 160)
                            Spacer(minLength: 0)
                            PaeoniaSkeletonLine(width: 52, height: 32)
                        }
                    }
                    .accessibilityHidden(!announces)
                }
            }
    }
}

private extension NotificationSettingsView {
    /// Turning a switch on here does nothing while iOS has notifications off for
    /// Paeonia, so say that plainly and offer the way to fix it.
    var systemDisabledNote: some View {
        noteCard(
            systemImage: "bell.slash.fill",
            title: .settingsNotificationsSystemOffTitle,
            message: .settingsNotificationsSystemOffMessage,
            buttonTitle: .settingsNotificationsOpenSettingsButton
        ) {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                openURL(url)
            }
        }
    }

    /// iOS has never asked, so nothing can arrive yet. Ask now with the real
    /// system prompt instead of sending the user to the Settings app.
    var systemNotAskedNote: some View {
        noteCard(
            systemImage: "bell.badge",
            title: .settingsNotificationsSystemNotAskedTitle,
            message: .settingsNotificationsSystemNotAskedMessage,
            buttonTitle: .settingsNotificationsTurnOnButton,
            isBusy: viewModel.isRequestingSystemPermission
        ) {
            Task {
                await viewModel.requestSystemNotificationPermission()
            }
        }
    }

    /// Only a phone without a connection is told to check it.
    func loadFailedNote(_ failure: PaeoniaFailure) -> some View {
        noteCard(
            systemImage: failure == .offline ? "wifi.exclamationmark" : "exclamationmark.circle",
            title: .settingsNotificationsLoadFailedTitle,
            message: failure == .offline
                ? .settingsNotificationsLoadFailedMessage
                : .settingsNotificationsLoadFailedLaterMessage,
            buttonTitle: .commonTryAgain
        ) {
            Task {
                await viewModel.loadNotificationSettings()
            }
        }
    }

    func noteCard(
        systemImage: String,
        title: LocalizedStringResource,
        message: LocalizedStringResource,
        buttonTitle: LocalizedStringResource,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                    Text(message)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: systemImage)
            }

            Button(action: action) {
                Text(buttonTitle)
                    .modifier(PaeoniaButtonLoadingModifier(isLoading: isBusy, spinnerColor: .paeoniaAccentPrimary))
            }
            .disabled(isBusy)
            .accessibilityValue(isBusy ? Text(.commonLoading) : Text(verbatim: ""))
        }
    }
}

#Preview {
    NavigationStack {
        NotificationSettingsView(viewModel: SettingsViewModel(), partnerName: "Oda")
    }
    .preferredColorScheme(.dark)
}
