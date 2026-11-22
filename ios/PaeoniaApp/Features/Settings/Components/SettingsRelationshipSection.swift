import SwiftUI

/// The More tab's relationship section: the partner's nickname, the couple's dates, the widget
/// photo, and the switches for location, "Show when I'm here" and the battery. A birthday that
/// isn't set yet leads the section and stands out, because reminders and countdowns need it. An
/// unset start date gets its own row too. Set dates move to the Important dates screen, since
/// they rarely change.
struct SettingsRelationshipSection: View {
    /// Hidden while there is no partner.
    let nicknameRow: PartnerNicknameSettingsRow?
    let relationshipDateRow: RelationshipDateSettingsRow
    /// Hidden while there is no couple dates model. The partner's row is also hidden
    /// while there is no partner.
    let yourBirthdayRow: BirthdaySettingsRow?
    let partnerBirthdayRow: BirthdaySettingsRow?
    let locationViewModel: LocationMapViewModel
    let partnerName: String
    /// Hidden while there is no partner.
    var widgetPhotoRow: WidgetPhotoSettingsRow?

    var body: some View {
        Section {
            if let yourBirthdayRow, !yourBirthdayRow.isSet {
                yourBirthdayRow
            }

            if let partnerBirthdayRow, !partnerBirthdayRow.isSet {
                partnerBirthdayRow
            }

            if let nicknameRow {
                nicknameRow
            }

            if hasSetDate {
                datesLink
            }

            if !relationshipDateRow.isSet {
                relationshipDateRow
            }

            if let widgetPhotoRow {
                widgetPhotoRow
            }

            LocationSharingRow(viewModel: locationViewModel, partnerName: partnerName)
            PresenceSettingsRow(partnerName: partnerName)
            BatterySettingsRow(partnerName: partnerName)
        } header: {
            Text(.settingsRelationshipSectionTitle)
        }
    }

    private var datesLink: some View {
        NavigationLink {
            RelationshipDatesSettingsView(
                relationshipDateRow: relationshipDateRow,
                yourBirthdayRow: yourBirthdayRow,
                partnerBirthdayRow: partnerBirthdayRow
            )
            .analyticsScreen("settings_dates")
        } label: {
            SettingsMenuLabel(.settingsRelationshipDatesTitle, systemImage: "calendar")
        }
    }

    private var hasSetDate: Bool {
        relationshipDateRow.isSet || yourBirthdayRow?.isSet == true || partnerBirthdayRow?.isSet == true
    }
}
