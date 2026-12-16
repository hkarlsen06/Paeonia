import SwiftUI

/// What a screen shows when a reaction could not be saved.
enum ReactionFailureBanner {
    /// Only a phone without a connection is told to check it.
    static func content(for failure: PaeoniaFailure) -> PaeoniaBannerContent {
        .error(
            title: String(localized: .reactionsErrorTitle),
            message: failure == .offline
                ? String(localized: .commonOfflineMessage)
                : String(localized: .reactionsErrorFailed),
            timing: .forFailure(failure)
        )
    }
}

/// The row of emoji for reacting to `target`: the ones this person used last first, filled up
/// with the usual ones. Choosing an emoji puts it on `target`, choosing it again takes it back,
/// and the change shows at once. A refusal puts the earlier reaction back and says so in the
/// banner. Nothing shows where no `ReactionStore` is in the environment.
struct ReactionPickerRow: View {
    let target: ReactionTarget
    /// Shown on its own glass capsule. A popover brings its own background, so it turns this off.
    var isFramed = true
    /// Runs when an emoji is chosen, for example to close the popover the row is in.
    var onPicked: () -> Void = {}

    @Environment(ReactionStore.self) private var store: ReactionStore?
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let palette = ReactionPalette.shared

    var body: some View {
        if let store {
            let own = store.ownReaction(on: target)
            row(own: own)
                .padding(PaeoniaSpacing.space4)
                .modifier(PickerFrame(isFramed: isFramed))
                .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: own)
                .accessibilityElement(children: .contain)
        }
    }

    @ViewBuilder
    private func row(own: String?) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            PaeoniaFittingScroll(maxHeight: 400) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44)), count: 3)) {
                    choices(own: own)
                }
            }
            .frame(idealWidth: 280)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space2) { choices(own: own) }
                    .fixedSize(horizontal: true, vertical: false)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44)), count: 3)) {
                    choices(own: own)
                }
                .frame(idealWidth: 280)
            }
        }
    }

    private func choices(own: String?) -> some View {
            ForEach(palette.emojis, id: \.self) { emoji in
                let isOwn = own == emoji
                let label: LocalizedStringResource = isOwn ? .reactionsRemove : .reactionsAdd(emoji)
                Button {
                    pick(emoji)
                } label: {
                    Text(verbatim: emoji)
                        .font(.title2)
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            if isOwn {
                                Circle().fill(.paeoniaSurfaceHighlight)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if isOwn {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.paeoniaTextPrimary, .paeoniaBackgroundPrimary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(label))
                .accessibilityAddTraits(isOwn ? .isSelected : [])
            }
    }

    private func pick(_ emoji: String) {
        onPicked()
        guard let store else { return }
        Task {
            if let failure = await store.toggle(emoji, on: target) {
                bannerCenter.show(ReactionFailureBanner.content(for: failure))
            }
        }
    }

    private struct PickerFrame: ViewModifier {
        let isFramed: Bool
        @Environment(\.dynamicTypeSize) private var dynamicTypeSize

        func body(content: Content) -> some View {
            if isFramed, dynamicTypeSize.isAccessibilitySize {
                content.paeoniaGlassEffect(.regular, in: .rect(cornerRadius: PaeoniaRadius.standard))
            } else if isFramed {
                content.paeoniaGlassEffect(.regular, in: Capsule())
            } else {
                content
            }
        }
    }
}

/// A small button for tight places that opens `ReactionPickerRow` in a popover. Its face shows
/// the user's own reaction, or a smiling face before they react.
struct ReactionPickerButton: View {
    enum Style {
        /// A round glass button, for a corner of a card or a row.
        case floating
        /// The bare glyph, for the navigation bar, which draws the button's glass itself.
        case toolbar
        /// A glass pill with both people's reactions, and a small smiling face while the user
        /// has none, so one control both shows the reactions and takes the user's.
        case pill
    }

    let target: ReactionTarget
    var style: Style = .floating

    @Environment(ReactionStore.self) private var store: ReactionStore?
    @State private var isPickerOpen = false

    var body: some View {
        if let store {
            styled(Button {
                isPickerOpen = true
            } label: {
                if style == .pill {
                    pillFace(store: store)
                } else {
                    glyph(own: store.ownReaction(on: target))
                }
            })
            .accessibilityLabel(Text(.reactionsButton))
            .accessibilityValue(Text(verbatim: ReactionBadge.spokenDescription(
                of: store.reactions(on: target), participants: store.participants
            )))
            .popover(isPresented: $isPickerOpen) {
                ReactionPickerRow(target: target, isFramed: false) { isPickerOpen = false }
                    .padding(PaeoniaSpacing.space4)
                    .presentationCompactAdaptation(.popover)
            }
        }
    }

    @ViewBuilder
    private func styled(_ button: some View) -> some View {
        switch style {
        case .floating: button.buttonStyle(PaeoniaGlassCircleButtonStyle())
        case .toolbar: button.buttonStyle(.plain)
        case .pill: button.buttonStyle(PillStyle())
        }
    }

    @ViewBuilder
    private func pillFace(store: ReactionStore) -> some View {
        let reactions = store.reactions(on: target)
        if reactions.isEmpty {
            glyph(own: nil)
        } else {
            HStack(spacing: PaeoniaSpacing.space4) {
                ReactionEmojis(reactions: reactions, font: .callout)
                if store.ownReaction(on: target) == nil {
                    Image(systemName: "face.smiling")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.paeoniaTextSecondary)
                        .transition(.paeoniaPop)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private struct PillStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .reactionPill(isInteractive: true)
                .paeoniaTapTarget()
        }
    }

    @ViewBuilder
    private func glyph(own: String?) -> some View {
        if let own {
            Text(verbatim: own)
                .font(.callout)
        } else {
            Image(systemName: "face.smiling")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityHidden(true)
        }
    }
}

/// The reactions on `target` in one pill. Where the user may react, a tap on it opens the emoji
/// row. Where they can't, it shows only once someone has reacted. Used where a row, a card or a
/// header has little room.
struct ReactionControl: View {
    let target: ReactionTarget
    var canReact = true

    @Environment(ReactionStore.self) private var store: ReactionStore?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let store {
            Group {
                if canReact {
                    ReactionPickerButton(target: target, style: .pill)
                        .clearsDeliveredReactions(on: store.partnerReaction(on: target) == nil ? nil : target)
                } else {
                    StoredReactionBadge(target: target, style: .control)
                }
            }
            // The pill grows or shrinks around an emoji that pops in or out.
            .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: store.reactions(on: target))
        }
    }
}
