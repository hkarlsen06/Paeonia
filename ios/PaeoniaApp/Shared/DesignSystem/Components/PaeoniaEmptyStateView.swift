import SwiftUI

package struct PaeoniaEmptyStateView<Action: View>: View {
    private let title: LocalizedStringResource
    private let message: LocalizedStringResource?
    private let verbatimMessage: String?
    private let systemImage: String?
    private let illustration: ImageResource?
    private let action: Action

    @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 32
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var illustrationSettled = false

    /// The width of an illustration. The art is imported for about this size.
    private var illustrationWidth: CGFloat { 150 }

    package init(
        title: LocalizedStringResource,
        message: LocalizedStringResource? = nil,
        systemImage: String? = nil,
        illustration: ImageResource? = nil,
        @ViewBuilder action: () -> Action
    ) {
        self.title = title
        self.message = message
        verbatimMessage = nil
        self.systemImage = systemImage
        self.illustration = illustration
        self.action = action()
    }

    /// For a message the app did not write, shown character for character. As a localized string its
    /// Markdown would be read, and a link could then hide where it leads.
    package init(
        title: LocalizedStringResource,
        verbatimMessage: String?,
        systemImage: String? = nil,
        @ViewBuilder action: () -> Action
    ) {
        self.title = title
        message = nil
        self.verbatimMessage = verbatimMessage
        self.systemImage = systemImage
        illustration = nil
        self.action = action()
    }

    package var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            image

            VStack(spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(illustration == nil ? PaeoniaTypography.title : PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)

                if let messageText {
                    messageText
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            action
        }
        // A short stack of copy and a button, so it stays phone-sized on an iPad, as
        // the onboarding screens do. Callers give it the system's side margins.
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .padding(.vertical, PaeoniaSpacing.space8)
    }

    private var messageText: Text? {
        message.map { Text($0) } ?? verbatimMessage.map { Text(verbatim: $0) }
    }

    @ViewBuilder
    private var image: some View {
        if let illustration {
            // Settles in once: it rises a little and grows to full size on a soft spring.
            Image(illustration)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: illustrationWidth)
                .animation(reduceMotion ? nil : PaeoniaMotion.illustrationEntrance) {
                    $0.scaleEffect(illustrationSettled || reduceMotion ? 1 : 0.95)
                        .offset(y: illustrationSettled || reduceMotion ? 0 : PaeoniaSpacing.space8)
                        .opacity(illustrationSettled || reduceMotion ? 1 : 0)
                }
                .onAppear { illustrationSettled = true }
                .accessibilityHidden(true)
        } else if let systemImage {
            Image(systemName: systemImage)
                .font(.system(size: min(iconSize, 52), weight: .medium))
                .foregroundStyle(.paeoniaOrnament)
                .accessibilityHidden(true)
        }
    }
}

extension PaeoniaEmptyStateView where Action == EmptyView {
    package init(
        title: LocalizedStringResource,
        message: LocalizedStringResource? = nil,
        systemImage: String? = nil,
        illustration: ImageResource? = nil
    ) {
        self.init(title: title, message: message, systemImage: systemImage, illustration: illustration) {
            EmptyView()
        }
    }
}
