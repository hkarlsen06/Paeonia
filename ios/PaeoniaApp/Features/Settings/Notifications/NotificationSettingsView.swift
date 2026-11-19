import SwiftUI
import UIKit

/// Everything Paeonia can tell you about, grouped by who it comes from.
///
/// Each switch saves on its own. A failed save puts the switch back and the More tab
/// shows the banner, so the screen never claims a setting stuck when it did not.
struct NotificationSettingsView: View {
    let viewModel: SettingsViewModel
    /// Names the partner in the copy instead of saying "your partner".
    let partnerName: String

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Group {
                // A blocked system setting or a failed load explains every switch
                // below it, so it goes first.
                switch viewModel.systemNotificationPermission {
                case .denied:
                    systemDisabledNote
                case .notAsked:
                    systemNotAskedNote
                case .allowed:
                    if case let .failed(failure) = viewModel.notificationLoadState {
                        loadFailedNote(failure)
                    }
                }

                partnerSection
                remindersSection
                lockScreenSection
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        // The time picker row glides in and out with the switch. The switch saves in
        // a task, so the animation sits here instead of around the binding's setter.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.questionTime.isEnabled)
        .paeoniaGroupedList()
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

    /// With notifications off in iOS, nothing arrives whatever the switches say.
    private var canChangeSettings: Bool {
        viewModel.isNotificationSettingsLoaded && viewModel.systemNotificationPermission != .denied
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
    private var lockScreenSection: some View {
        Section {
            toggleRow(
                .lockScreenDetails,
                title: .settingsNotificationsLockScreenDetailsTitle,
                subtitle: .settingsNotificationsLockScreenDetailsSubtitle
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
                    Task { await viewModel.setQuestionTime(isEnabled: newValue) }
                }
            )
        ) {
            Text(.settingsNotificationsQuestionTimeTitle)
            Text(.settingsNotificationsQuestionTimeSubtitle)
        }
        .disabled(!canChangeSettings)

        if viewModel.questionTime.isEnabled {
            DatePicker(
                selection: Binding(
                    get: { viewModel.questionTime.time(on: Date()) },
                    set: { newValue in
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
                    Task { await viewModel.setNotificationPreference(kind, enabled: newValue) }
                }
            )
        ) {
            Text(title)
            if let subtitle { Text(subtitle) }
        }
        .disabled(!canChangeSettings)
    }

    /// Turning a switch on here does nothing while iOS has notifications off for
    /// Paeonia, so say that plainly and offer the way to fix it.
    private var systemDisabledNote: some View {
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
    private var systemNotAskedNote: some View {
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
    private func loadFailedNote(_ failure: PaeoniaFailure) -> some View {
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

    private func noteCard(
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
            }
            .disabled(isBusy)
        }
    }
}

#Preview {
    NavigationStack {
        NotificationSettingsView(viewModel: SettingsViewModel(), partnerName: "Oda")
    }
    .preferredColorScheme(.dark)
}
