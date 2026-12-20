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

/// A full-screen step shows the status as a round badge, the way other
/// explanation screens do. A Settings header keeps the small tile beside its text.
struct EncryptionStatusTile: View {
    let symbol: String
    let tone: EncryptionTone
    var prominent = false

    @ScaledMetric(relativeTo: .title) private var tileSize: CGFloat = 44
    @ScaledMetric(relativeTo: .title) private var glyphSize: CGFloat = 20
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSize: CGFloat = 76
    @ScaledMetric(relativeTo: .largeTitle) private var badgeGlyphSize: CGFloat = 34

    var body: some View {
        let side = prominent ? min(badgeSize, 104) : min(tileSize, 64)
        let shape = prominent
            ? AnyShape(.circle)
            : AnyShape(.rect(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        Image(systemName: symbol)
            .font(.system(size: prominent ? min(badgeGlyphSize, 46) : min(glyphSize, 30), weight: .semibold))
            .foregroundStyle(tone.color)
            .frame(width: side, height: side)
            .background(tone.color.paeoniaShade(.subtle), in: shape)
            .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// Set by `EncryptionStep`. A Settings page keeps every header and disclosure
    /// on the leading edge of its groups.
    @Entry var encryptionCentered = false
    /// A step pushed inside a tab rests its actions on the tab bar, not on the
    /// home indicator or a screen frame's margin.
    @Entry var encryptionStepAboveTabBar = false
}

/// The situation at a glance: a status tile, a title and at most one short line.
/// A step can draw its own art in place of the tile.
struct EncryptionHeader: View {
    var symbol: String?
    var illustration: ImageResource?
    var art: AnyView?
    var tone: EncryptionTone = .neutral
    let title: LocalizedStringResource
    var message: LocalizedStringResource?
    var titleFont = PaeoniaTypography.collectionHeroTitle
    var startsAtTitle = false

    @Environment(\.encryptionCentered) private var centered
    @AccessibilityFocusState(for: .voiceOver) private var announcesTitle: Bool

    var body: some View {
        let alignment: HorizontalAlignment = centered ? .center : .leading
        VStack(alignment: alignment, spacing: centered ? PaeoniaSpacing.space20 : PaeoniaSpacing.space16) {
            if let art {
                art
                    .accessibilityHidden(true)
            } else if let illustration {
                Image(illustration)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 156)
                    .accessibilityHidden(true)
            } else if let symbol {
                EncryptionStatusTile(symbol: symbol, tone: tone, prominent: centered)
            }
            VStack(alignment: alignment, spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(titleFont)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($announcesTitle)
                    .task(id: title) {
                        if startsAtTitle { announcesTitle = true }
                    }
                if let message {
                    Text(message)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
    }
}

/// One consequence or condition in one line, instead of a paragraph. The symbol sits in
/// the middle of however many lines the text takes.
struct EncryptionFact: View {
    let symbol: String
    let text: LocalizedStringResource

    @ScaledMetric(relativeTo: .body) private var column: CGFloat = 24

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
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
        .multilineTextAlignment(.leading)
    }
}

/// A short group of `EncryptionFact`s, such as what happens after an action. Under a
/// centered title, the group is centered too, as narrow as its lines allow.
struct EncryptionFacts<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.encryptionCentered) private var centered

    var body: some View {
        let layout = centered ? AnyLayout(EncryptionCenteredColumn()) : AnyLayout(EncryptionLeadingColumn())
        layout {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                content
            }
            .multilineTextAlignment(.leading)
        }
    }
}

/// Its content at the whole width, on the leading edge.
private struct EncryptionLeadingColumn: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

/// Its content in the middle, at the least width that wraps it into no more lines than
/// the whole width does, so the column has even room on both sides.
private struct EncryptionCenteredColumn: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        content.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
            proposal: ProposedViewSize(width: narrowest(content, within: bounds.width), height: nil)
        )
    }

    /// Taller means a line more, so it searches for the least width at the full height.
    private func narrowest(_ content: LayoutSubview, within width: CGFloat) -> CGFloat {
        guard width.isFinite else { return width }
        let height = { (width: CGFloat) in content.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let full = height(width)
        var low: CGFloat = 0
        var high = width
        while high - low > 1 {
            let middle = (low + high) / 2
            if height(middle) <= full {
                high = middle
            } else {
                low = middle
            }
        }
        return min(high.rounded(.up), width)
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
    @Environment(\.encryptionCentered) private var centered

    private var state: Binding<Bool> { expansion ?? $locallyExpanded }
    private var isExpanded: Bool { state.wrappedValue }

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: PaeoniaSpacing.space12) {
            Button {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                    state.wrappedValue.toggle()
                }
            } label: {
                label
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

    private var label: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.bodyEmphasis)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.paeoniaAccentPrimary)
        .multilineTextAlignment(centered ? .center : .leading)
        .frame(
            maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight,
            alignment: centered ? .center : .leading
        )
        .contentShape(Rectangle())
    }
}

/// A full-screen encryption step. The step's progress stays above the scroll,
/// and the status, title, message and choices sit as one group a little above the
/// middle of the space between it and the actions. Lines and links center on that
/// group; facts, codes and choice rows still read from their own leading edge.
/// Large text, a landscape phone or a field in the content scroll everything,
/// progress and actions included, from the top.
struct EncryptionStep<Content: View>: View {
    var progress: EncryptionProgress?
    var symbol: String?
    var illustration: ImageResource?
    var art: AnyView?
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
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.encryptionStepAboveTabBar) private var aboveTabBar

    private var scrollsActions: Bool {
        // On a short screen VoiceOver can move between the two pinned bars
        // without visiting the code. Keep the whole step in reading order.
        inlineActions || usesVoiceOver || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    private var pinsProgress: Bool { progress != nil && !scrollsActions }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                page
            }
            // Short content sits where the eye lands first. Taller content scrolls from the top.
            .defaultScrollAnchor(.paeoniaOpticalCenter, for: .alignment)
            .scrollIndicators(scrollsActions ? .automatic : .hidden)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .top, spacing: 0) { pinnedProgress }
            .paeoniaBottomBar(spacing: 0) {
                if !scrollsActions && (primary != nil || secondary != nil) {
                    // Match the space above and between the actions.
                    actions
                        .padding(.top, PaeoniaSpacing.space12)
                        .padding(.bottom, aboveTabBar ? PaeoniaSpacing.space12 : 0)
                        .onboardingBottomBarFade()
                        .launchEntrance(order: 3)
                }
            }
            .screenEntranceGroup()
            .transaction(value: scrollTarget) { transaction in
                guard let scrollTarget else { return }
                // The old page can still fit while a disclosure is opening.
                // Wait for its layout before trying to scroll to the new text.
                let interaction = AppInteraction.generation
                transaction.addAnimationCompletion(criteria: .removed) {
                    guard interaction == AppInteraction.generation else { return }
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        proxy.scrollTo(scrollTarget, anchor: .bottom)
                    }
                }
            }
        }
    }

    // The bar sits above the scroll in layout, so ask VoiceOver to read the step first.
    @ViewBuilder
    private var pinnedProgress: some View {
        if pinsProgress {
            progress
                .padding(.top, PaeoniaSpacing.space16)
                .padding(.bottom, PaeoniaSpacing.space8)
                .accessibilitySortPriority(1)
                .launchEntrance(order: 1)
        }
    }

    private var page: some View {
        VStack(spacing: PaeoniaSpacing.space32) {
            VStack(spacing: PaeoniaSpacing.space24) {
                if !pinsProgress {
                    progress
                }
                EncryptionHeader(
                    symbol: symbol, illustration: illustration, art: art, tone: tone, title: title, message: message,
                    startsAtTitle: usesVoiceOver && progress == nil
                )
            }
            .launchEntrance(order: 1)
            VStack(spacing: PaeoniaSpacing.space24) {
                content
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .launchEntrance(order: 2)
            if scrollsActions {
                actions
                    .launchEntrance(order: 3)
            }
        }
        .environment(\.encryptionCentered, true)
        .padding(.top, progress != nil && !pinsProgress ? PaeoniaSpacing.space16 : PaeoniaSpacing.space24)
        .padding(.bottom, PaeoniaSpacing.space24)
        .frame(maxWidth: .infinity)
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
