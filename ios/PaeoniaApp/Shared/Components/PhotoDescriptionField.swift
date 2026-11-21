import SwiftUI

struct PhotoDescriptionField: View {
    @Binding var text: String
    var alwaysVisible = false
    @AccessibilityPresentation(.media) private var showsMedia

    var body: some View {
        if alwaysVisible || showsMedia || PhotoDescription.isTooLong(text) {
            PaeoniaMultilineTextField(text: $text, label: .mediaAccessibilityPhotoDescription)
            .lineLimit(2...5)
            .font(PaeoniaTypography.body)
            .accessibilityHint(Text(.mediaAccessibilityPhotoHelp))
        }
        if PhotoDescription.isTooLong(text) {
            Text(.mediaAccessibilityTooLong)
                .foregroundStyle(.paeoniaErrorText)
        }
    }
}

nonisolated enum PhotoDescription {
    /// The longest description or voice transcript the server takes (`MEDIA_DESCRIPTION_MAX_LENGTH`).
    static let maximumLength = 2_000

    /// Whether the server would refuse the text, which it trims before it counts.
    static func isTooLong(_ text: String?) -> Bool {
        DailyAnswerDraft.measuredLength(of: text ?? "") > maximumLength
    }

    static func label(_ text: String?) -> String {
        text?.trimmedNonEmpty ?? String(localized: .mediaAccessibilityPhotoMissing)
    }
}
