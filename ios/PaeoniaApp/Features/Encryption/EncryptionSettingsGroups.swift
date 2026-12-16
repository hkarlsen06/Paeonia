import SwiftUI

/// The encryption settings read like the You tab's grouped list, but every row
/// stays in the layout tree, so an action below the fold at large text sizes is
/// still there to reach. The header sits on the background, above the groups.
struct EncryptionSettingsGroups<Header: View, Content: View>: View {
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space32) {
                header
                    .padding(.horizontal, PaeoniaSpacing.space16)
                ForEach(sections: content) { section in
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                        if !section.header.isEmpty {
                            section.header
                                .font(PaeoniaTypography.sectionTitle)
                                .foregroundStyle(.paeoniaTextSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, PaeoniaSpacing.space16)
                        }
                        if !section.content.isEmpty {
                            rows(section)
                        }
                        if !section.footer.isEmpty {
                            section.footer
                                .font(.footnote)
                                .foregroundStyle(.paeoniaTextSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, PaeoniaSpacing.space16)
                        }
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, PaeoniaSpacing.space24)
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth()
        }
        .scrollDismissesKeyboard(.interactively)
        // A sheet opened from a centered step still reads like Settings.
        .environment(\.encryptionCentered, false)
        .tint(.paeoniaAccentPrimary)
        .paeoniaScreenBackground()
    }

    private func rows(_ section: SectionConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(section.content) { row in
                if row.id != section.content.first?.id {
                    Divider()
                        .padding(.leading, PaeoniaSpacing.space16)
                }
                // Each row pads itself, so a button's target reaches the row's edges.
                row
                    .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(.paeoniaSurfacePrimary)
        .clipShape(.rect(cornerRadius: PaeoniaRadius.standard, style: .continuous))
        .buttonStyle(EncryptionRowButtonStyle())
    }
}

/// A row lights up under the finger, as a list row does.
struct EncryptionRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : PaeoniaShade.medium.rawValue)
            .background(configuration.isPressed ? Color.paeoniaSurfacePressed : .clear)
    }
}

/// One settings row: a plain glyph, a title with an optional second line, an optional
/// value at the end and a chevron when it opens a screen. The glyph takes the accent
/// on a row that can be tapped, and the ornament on one that only shows something.
struct EncryptionRowLabel: View {
    enum Accessory {
        case none
        case chevron
    }

    enum ValueStyle {
        case plain
        /// A short code to compare, in a capsule of its own.
        case code
    }

    let title: Text
    var detail: Text?
    var value: Text?
    var valueStyle = ValueStyle.plain
    var symbol: String?
    var symbolColor = Color.paeoniaAccentPrimary
    var accessory = Accessory.none
    var titleColor = Color.paeoniaTextPrimary

    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 28

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(symbolColor)
                    .frame(width: iconColumn)
                    .accessibilityHidden(true)
            }
            EncryptionRowContent {
                text
            } accessory: {
                if let value {
                    styled(value)
                }
            }
            if accessory == .chevron {
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .encryptionRowPadding()
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func styled(_ value: Text) -> some View {
        switch valueStyle {
        case .plain:
            value
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        case .code:
            value
                .font(PaeoniaTypography.bodyEmphasis.monospaced())
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space4)
                .background(.paeoniaSurfaceSecondary, in: .capsule)
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            title
                .font(PaeoniaTypography.body)
                .foregroundStyle(titleColor)
            if let detail {
                detail
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Move the value or QR action below its label as type grows. Keep one
/// copy of each control so it retains its accessibility identity.
struct EncryptionRowContent<Label: View, Accessory: View>: View {
    @ViewBuilder let label: Label
    @ViewBuilder let accessory: Accessory

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        layout {
            label.frame(maxWidth: .infinity, alignment: .leading)
            accessory
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
        }
    }
}

extension EncryptionRowLabel {
    init(
        _ title: LocalizedStringResource,
        detail: LocalizedStringResource? = nil,
        value: Text? = nil,
        symbol: String? = nil,
        symbolColor: Color = .paeoniaAccentPrimary,
        accessory: Accessory = .none,
        titleColor: Color = .paeoniaTextPrimary
    ) {
        self.init(
            title: Text(title),
            detail: detail.map { Text($0) },
            value: value,
            symbol: symbol,
            symbolColor: symbolColor,
            accessory: accessory,
            titleColor: titleColor
        )
    }
}

extension View {
    /// The inset of a row's content inside `EncryptionSettingsGroups`.
    func encryptionRowPadding() -> some View {
        padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
