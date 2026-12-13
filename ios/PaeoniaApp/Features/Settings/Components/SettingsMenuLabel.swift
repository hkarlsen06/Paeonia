import SwiftUI

/// The label of a row on the You tab's menu: the title beside a plum icon tile, and
/// the row's current state in secondary text at the end when it has one. Pushed
/// settings screens draw plain glyphs instead.
///
/// A prominent row fills its tile and puts its value on a filled capsule, for something
/// missing that the couple should add soon, such as a birthday.
struct SettingsMenuLabel: View {
    private let title: Text
    private let systemImage: String
    private let value: Text?
    private let isProminent: Bool

    init(_ title: LocalizedStringResource, systemImage: String, value: Text? = nil) {
        self.title = Text(title)
        self.systemImage = systemImage
        self.value = value
        isProminent = false
    }

    init(verbatim title: String, systemImage: String, value: Text? = nil, isProminent: Bool = false) {
        self.title = Text(verbatim: title)
        self.systemImage = systemImage
        self.value = value
        self.isProminent = isProminent
    }

    var body: some View {
        Label {
            if let value {
                // Keep the value under the title's leading edge when a long
                // name, a date or the birthday action needs a line of its own.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PaeoniaSpacing.space12) {
                        title.fixedSize()
                        Spacer(minLength: 0)
                        accessory(value).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                        title
                        accessory(value)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                title.fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            SettingsMenuIcon(systemName: systemImage, isProminent: isProminent)
        }
        .labelStyle(SettingsMenuLabelStyle())
        .foregroundStyle(.paeoniaTextPrimary)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private func accessory(_ value: Text) -> some View {
        if isProminent {
            value
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space4)
                .background(Color.paeoniaAccentWell, in: .capsule)
        } else {
            value.foregroundStyle(.paeoniaTextSecondary)
        }
    }
}

/// Starts the tile where the row's content starts, on the same line as the section header
/// above it. A list puts a plain `Label`'s icon column 4 points further out than its header.
struct SettingsMenuLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var spacing = PaeoniaSpacing.space12
    /// How far the tile reaches into the row's padding above and below, as a list lets a
    /// `Label`'s icon do, so the row stays as tall as a row of text.
    @ScaledMetric(relativeTo: .body) private var overhang = PaeoniaSpacing.space4

    func makeBody(configuration: Configuration) -> some View {
        HStack(
            alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center,
            spacing: min(spacing, PaeoniaSpacing.space16)
        ) {
            configuration.icon
                .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -overhang)
            configuration.title
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}

/// A plum SF Symbol on a soft plum tile. Every menu row uses the same colors, since
/// the design guide rules out a color per row. A prominent tile is filled instead.
struct SettingsMenuIcon: View {
    let systemName: String
    var isProminent = false

    @ScaledMetric(relativeTo: .body) private var tileSize: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var glyphSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var cornerRadius = PaeoniaRadius.radius8

    var body: some View {
        // Fitted to a box, because a wide symbol such as the game controller at a
        // fixed font size is wider than the tile.
        Image(systemName: systemName)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .frame(width: min(glyphSize, 24), height: min(glyphSize, 24))
            .foregroundStyle(isProminent ? .paeoniaTextInverse : .paeoniaAccentPrimary)
            .frame(width: min(tileSize, 40), height: min(tileSize, 40))
            .background(
                isProminent ? Color.paeoniaAccentPrimary : Color.paeoniaAccentWell,
                in: .rect(cornerRadius: min(cornerRadius, PaeoniaRadius.radius12), style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
