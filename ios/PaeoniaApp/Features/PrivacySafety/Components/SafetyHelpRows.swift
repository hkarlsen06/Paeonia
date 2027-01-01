import SwiftUI

/// Help lines for someone whose relationship feels unsafe. They show for everyone, whatever reason a
/// report has, so a partner who sees the screen learns nothing from them.
///
/// The phone's region picks the lines, not its language. Many partners live in two countries, so a
/// phone set to Norway gets the way to help lines in other countries too.
struct SafetyHelpRows: View {
    @Environment(\.locale) private var locale

    private static let norwegianLine = URL(string: "tel:116006")
    private static let directory = URL(string: "https://findahelpline.com")

    var body: some View {
        VStack(spacing: 0) {
            if locale.isInNorway, let line = Self.norwegianLine {
                row(
                    to: line, title: .safetyHelpNorwayTitle, message: .safetyHelpNorwayMessage,
                    systemImage: "phone", accessory: nil)
                    .accessibilityIdentifier("safety.help.norway")
                Divider()
                    .overlay(.paeoniaBorder)
            }
            if let directory = Self.directory {
                row(
                    to: directory, title: locale.isInNorway ? .safetyHelpAbroadTitle : .safetyHelpDirectoryTitle,
                    message: .safetyHelpDirectoryMessage, systemImage: "globe", accessory: .externalLink)
                    .accessibilityIdentifier("safety.help.directory")
            }
        }
    }

    private func row(
        to destination: URL, title: LocalizedStringResource, message: LocalizedStringResource,
        systemImage: String, accessory: PaeoniaDisclosureRow.Accessory?
    ) -> some View {
        Link(destination: destination) {
            PaeoniaDisclosureRow(title: title, message: message, systemImage: systemImage, accessory: accessory)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.paeoniaPressableRow)
    }
}

/// The help on the report page: whom to call when someone is in danger, and the help lines.
struct SafetyHelpCard: View {
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(locale.isInNorway ? .safetyHelpEmergencyNorway : .safetyHelpEmergency)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            PaeoniaCard(padding: 0, surface: .raised) {
                SafetyHelpRows()
            }
            .paeoniaMarginOffset()
        }
    }
}

private extension Locale {
    var isInNorway: Bool { region == .norway }
}
