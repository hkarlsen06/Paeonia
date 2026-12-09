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
        if let value, isProminent {
            // Not LabeledContent, which drops a value that doesn't fit below the icon.
            // The title wraps instead, so the capsule stays at the end of the row.
            HStack(spacing: PaeoniaSpacing.space12) {
                label
                Spacer(minLength: 0)
                value
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextInverse)
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .padding(.vertical, PaeoniaSpacing.space4)
                    .background(Color.paeoniaAccentPrimary, in: .capsule)
                    .fixedSize()
            }
        } else if let value {
            LabeledContent {
                value.foregroundStyle(.paeoniaTextSecondary)
            } label: {
                label
            }
        } else {
            label
        }
    }

    private var label: some View {
        Label {
            title.foregroundStyle(.paeoniaTextPrimary)
        } icon: {
            SettingsMenuIcon(systemName: systemImage, isProminent: isProminent)
        }
        .labelStyle(SettingsMenuLabelStyle())
    }
}

/// Starts the tile where the row's content starts, on the same line as the section header
/// above it. A list puts a plain `Label`'s icon column 4 points further out than its header.
struct SettingsMenuLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var spacing = PaeoniaSpacing.space12
    /// How far the tile reaches into the row's padding above and below, as a list lets a
    /// `Label`'s icon do, so the row stays as tall as a row of text.
    @ScaledMetric(relativeTo: .body) private var overhang = PaeoniaSpacing.space4

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
                .padding(.vertical, -overhang)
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
            .frame(width: glyphSize, height: glyphSize)
            .foregroundStyle(isProminent ? .paeoniaTextInverse : .paeoniaAccentPrimary)
            .frame(width: tileSize, height: tileSize)
            .background(
                isProminent ? Color.paeoniaAccentPrimary : Color.paeoniaAccentWell,
                in: .rect(cornerRadius: cornerRadius, style: .continuous)
            )
            .accessibilityHidden(true)
    }
}
