import SwiftUI

/// What the status at the top of an encryption screen says at a glance. It is the
/// only colored symbol on a screen, so the rest stays quiet.
enum EncryptionTone {
    case checked
    case neutral
    case attention

    var color: Color {
        switch self {
        case .checked: .paeoniaSuccess
        case .neutral: .paeoniaOrnament
        case .attention: .paeoniaWarning
        }
    }
}

struct EncryptionStatusTile: View {
    let symbol: String
    let tone: EncryptionTone

    @ScaledMetric(relativeTo: .title) private var tileSize: CGFloat = 44
    @ScaledMetric(relativeTo: .title) private var glyphSize: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: min(glyphSize, 30), weight: .semibold))
            .foregroundStyle(tone.color)
            .frame(width: min(tileSize, 64), height: min(tileSize, 64))
            .background(
                tone.color.paeoniaShade(.subtle),
                in: .rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}

/// The situation at a glance: a status tile, a title and at most one short line.
struct EncryptionHeader: View {
    let symbol: String
    var tone: EncryptionTone = .neutral
    let title: LocalizedStringResource
    var message: LocalizedStringResource?
    var titleFont = PaeoniaTypography.collectionHeroTitle

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            EncryptionStatusTile(symbol: symbol, tone: tone)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One consequence or condition in one line, instead of a paragraph.
struct EncryptionFact: View {
    let symbol: String
    let text: LocalizedStringResource

    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 24

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
            Image(systemName: symbol)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: column)
                .accessibilityHidden(true)
            Text(text)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A short labelled group of facts, such as what happens after an action.
struct EncryptionFacts<Content: View>: View {
    var title: LocalizedStringResource?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if let title {
                Text(title)
                    .paeoniaEyebrowStyle()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Details on demand. The label names what opens, such as "Still stuck?".
struct EncryptionDisclosure<Content: View>: View {
    let title: LocalizedStringResource
    let identifier: String
    var expansion: Binding<Bool>?
    @ViewBuilder let content: Content

    @State private var locallyExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: Binding<Bool> { expansion ?? $locallyExpanded }
    private var isExpanded: Bool { state.wrappedValue }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Button {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                    state.wrappedValue.toggle()
                }
            } label: {
                HStack(spacing: PaeoniaSpacing.space8) {
                    Text(title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.paeoniaAccentPrimary)
                .multilineTextAlignment(.leading)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(
                Text(isExpanded ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed)
            )
            .accessibilityIdentifier(identifier)

            if isExpanded {
                content
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A full-screen encryption step. Everything shares one leading edge. The step
/// reads from the top, and the primary action waits under the thumb, unless large
/// text or a field in the content needs the actions to scroll with it.
struct EncryptionStep<Content: View>: View {
    var progress: EncryptionProgress?
    let symbol: String
    var tone: EncryptionTone = .neutral
    let title: LocalizedStringResource
    var message: LocalizedStringResource?
    var primary: OnboardingStepAction?
    var primaryContext: LocalizedStringResource?
    var secondary: OnboardingStepAction?
    var inlineActions = false
    /// A view in the content to scroll into sight each time this changes.
    var scrollTarget: AnyHashable?
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scrollsActions: Bool {
        inlineActions || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                page
            }
            .scrollIndicators(scrollsActions ? .automatic : .hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .paeoniaBottomBar(spacing: 0) {
                if !scrollsActions {
                    actions
                        .padding(.top, PaeoniaSpacing.space12)
                        .onboardingBottomBarFade()
                        .launchEntrance(order: 3)
                }
            }
            .screenEntranceGroup()
            .transaction(value: scrollTarget) { transaction in
                guard let scrollTarget else { return }
                // The old page can still fit while a disclosure is opening.
                // Wait for its layout before trying to scroll to the new text.
                transaction.addAnimationCompletion(criteria: .removed) {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        proxy.scrollTo(scrollTarget, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var page: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space32) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                progress
                EncryptionHeader(symbol: symbol, tone: tone, title: title, message: message)
            }
            .launchEntrance(order: 1)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .launchEntrance(order: 2)
            if scrollsActions {
                actions
                    .launchEntrance(order: 3)
            }
        }
        .padding(.top, progress == nil ? PaeoniaSpacing.space32 : PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // After navigation or an alert, VoiceOver can restore focus directly to the action.
    // Preserve the decision or failure there, including a step only when one is shown.
    private var primaryReadout: Text {
        let phrases = [progress?.position, primaryContext].compactMap { $0 }
        return Text(verbatim: phrases.map { String(localized: $0) }.joined(separator: ". "))
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if let primary {
                Button(action: primary.action) {
                    Text(primary.title)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: primary.isLoading))
                .accessibilityValue(primaryReadout, isEnabled: primaryContext != nil && !primary.isLoading)
                .disabled(!primary.isEnabled || primary.isLoading)
                .accessibilityIdentifier(primary.identifier ?? "")
            }
            if let secondary {
                Button(action: secondary.action) {
                    Text(secondary.title)
                }
                .buttonStyle(PaeoniaQuietButtonStyle(isLoading: secondary.isLoading))
                .disabled(!secondary.isEnabled || secondary.isLoading)
                .accessibilityIdentifier(secondary.identifier ?? "")
                .frame(maxWidth: .infinity)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: primary == nil)
    }
}
