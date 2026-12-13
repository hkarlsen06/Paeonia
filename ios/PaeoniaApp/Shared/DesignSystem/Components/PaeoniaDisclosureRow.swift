import SwiftUI

/// A tappable destination row inside a `PaeoniaCard`: leading icon, title with
/// an optional supporting message, and a trailing affordance — a chevron for
/// in-app destinations, an outward arrow for links that leave the app, or none for an action.
/// Wrap it in the presenting `Button` or `NavigationLink`.
struct PaeoniaDisclosureRow: View {
    enum Accessory {
        case navigation
        case externalLink

        fileprivate var systemImage: String {
            switch self {
            case .navigation:
                "chevron.right"
            case .externalLink:
                "arrow.up.right"
            }
        }
    }

    let title: LocalizedStringResource
    var message: LocalizedStringResource?
    let systemImage: String
    var iconTint: Color = .paeoniaAccentPrimary
    var accessory: Accessory? = .navigation
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: systemImage)
                .font(PaeoniaTypography.bodyEmphasis)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(iconTint)
                .frame(width: typeSize >= .xxLarge ? PaeoniaSpacing.space32 : PaeoniaSpacing.space24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let message {
                    Text(message)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let accessory {
                Image(systemName: accessory.systemImage)
                    .font(PaeoniaTypography.caption)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, message == nil ? PaeoniaSpacing.space12 : PaeoniaSpacing.space16)
        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
        .contentShape(Rectangle())
    }
}
