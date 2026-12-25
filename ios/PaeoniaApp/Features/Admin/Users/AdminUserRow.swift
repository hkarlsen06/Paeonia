import SwiftUI

/// A user in a list: name, how they sign in, and a tag for banned users and admins.
struct AdminUserRow: View {
    package let name: String?
    package let provider: AuthProvider
    package let isAdmin: Bool
    package let isBanned: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    package init(user: AdminUserSummary) {
        name = user.displayName
        provider = user.authProvider
        isAdmin = user.isAdmin
        isBanned = user.isBanned
    }

    package var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))

        layout {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                AdminUserName(name: name)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)

                Text(provider.adminTitle)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

            if isAdmin || isBanned {
                AdminUserTags(isAdmin: isAdmin, isBanned: isBanned)
            }
        }
        .padding(.vertical, PaeoniaSpacing.space4)
        .accessibilityElement(children: .combine)
    }
}

/// A name, or "No name" for someone who has not set one.
struct AdminUserName: View {
    package let name: String?

    package var body: some View {
        if let name = name?.trimmedNonEmpty {
            Text(name)
        } else {
            Text(.adminUserNoName)
        }
    }
}

/// The "Banned" and "Admin" tags. Banned is the one that can mean trouble, so it is red.
struct AdminUserTags: View {
    package let isAdmin: Bool
    package let isBanned: Bool

    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space4) { tags }
                .fixedSize()
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) { tags }
        }
    }

    @ViewBuilder
    private var tags: some View {
        if isAdmin {
            tag(.adminTagAdmin, color: .paeoniaAccentPrimary)
        }
        if isBanned {
            tag(.adminTagBanned, color: .paeoniaErrorText)
        }
    }

    private func tag(_ title: LocalizedStringResource, color: Color) -> some View {
        Text(title)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space2)
            .background(color.paeoniaShade(.subtle), in: Capsule())
    }
}

extension AuthProvider {
    var adminTitle: LocalizedStringResource {
        switch self {
        case .apple: .adminProviderApple
        case .google: .adminProviderGoogle
        case .email: .adminProviderEmail
        case .development, .unknown: .adminProviderUnknown
        }
    }
}

extension AdminUserDetail {
    /// The name for titles and sentences.
    var nameForMessages: String {
        displayName?.trimmedNonEmpty ?? String(localized: .adminUserNoName)
    }
}
