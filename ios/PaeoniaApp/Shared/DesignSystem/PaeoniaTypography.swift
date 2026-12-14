import SwiftUI

nonisolated enum PaeoniaTypography {
    static let display = Font.largeTitle.bold()
    static let largeTitle = Font.largeTitle.weight(.semibold)
    static let heroTitle = Font.title.weight(.semibold)
    static let title = Font.title2.weight(.semibold)
    static let sectionTitle = Font.headline
    static let body = Font.body
    static let bodyEmphasis = Font.body.weight(.semibold)
    static let caption = Font.caption
    static let button = Font.headline
    static let countdownNumber = Font.system(.largeTitle, design: .rounded).weight(.bold)
    /// A named collection, such as a question topic, in the brand's serif.
    static let collectionTitle = Font.system(.title3, design: .serif).weight(.semibold)
    /// A personal heading beside an illustration or photograph.
    static let illustratedTitle = Font.system(.title2, design: .serif).weight(.semibold)
    /// The large heading of a collection's own screen.
    static let collectionHeroTitle = Font.system(.title, design: .serif).weight(.semibold)

    /// The partner's name in the middle of the call screen.
    static let callName = Font.system(.largeTitle, design: .serif).weight(.semibold)
    /// What the call is doing under that name, such as its running time.
    static let callStatus = Font.title3.weight(.medium)

    /// The headline under the welcome widget that says what Paeonia is for.
    static let welcomeSummary = Font.system(.title3, design: .serif).weight(.medium)

    static func wordmark(size: CGFloat) -> Font {
        Font.system(size: size, weight: .semibold, design: .serif)
    }

    static let wordmarkTagline = Font.system(.body, design: .serif).weight(.semibold)
    static let wordmarkSubtitle = Font.system(.subheadline, design: .serif)
}

extension View {
    /// A named group of cards on a tab, such as waiting questions or active games.
    func paeoniaCollectionHeading() -> some View {
        font(PaeoniaTypography.collectionTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// Keep the width of each digit as a count changes. The caller sets the timing
    /// so that a rolling score or distance can follow its own reveal.
    func paeoniaRollingNumber(_ value: Double) -> some View {
        modifier(PaeoniaRollingNumber(value: value))
    }
}

private struct PaeoniaRollingNumber: ViewModifier {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .monospacedDigit()
            .contentTransition(reduceMotion ? .identity : .numericText(value: value))
    }
}
