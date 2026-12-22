import SwiftUI

/// Where the partner's photo is in a memory's carousel, seen from the photo this person has on screen.
nonisolated enum MemoryPartnerPhotoPosition: Equatable, Sendable {
    /// The partner has the same photo on screen.
    case here
    /// The partner's photo comes before the one on screen.
    case before
    /// The partner's photo comes after the one on screen.
    case after

    /// Nil while the partner has no photo of `photoIDs` on screen, or this person has none.
    init?(partnerPhotoID: UUID?, shownPhotoID: UUID?, photoIDs: [UUID]) {
        guard let partnerPhotoID, let shownPhotoID,
              let partnerIndex = photoIDs.firstIndex(of: partnerPhotoID),
              let shownIndex = photoIDs.firstIndex(of: shownPhotoID)
        else { return nil }
        if partnerIndex == shownIndex {
            self = .here
        } else {
            self = partnerIndex < shownIndex ? .before : .after
        }
    }

    /// On the same photo the face takes the top corner away from `avatarEdge`, where the partner's
    /// floating avatar or its tab would cover it.
    fileprivate func alignment(awayFrom avatarEdge: HorizontalEdge?) -> Alignment {
        switch self {
        case .here: avatarEdge == .trailing ? .topLeading : .topTrailing
        case .before: .leading
        case .after: .trailing
        }
    }
}

/// The partner's face on a memory's photos while both partners have the memory open. It sits in
/// a top corner of the photo while the partner looks at the same photo, and at the edge toward their
/// photo with a chevron while they look at another, where a tap scrolls to it. Fill the photo's
/// frame with it.
struct MemoryPartnerPhotoMarker: View {
    let position: MemoryPartnerPhotoPosition?
    let partnerName: String
    let partnerPhotoAssetID: UUID?
    let goToPartnerPhoto: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.callBubbleSource) private var overlay

    private static let faceSize: CGFloat = 28

    var body: some View {
        Group {
            if let position {
                marker(position)
                    .padding(PaeoniaSpacing.space4)
                    .frame(
                        maxWidth: .infinity, maxHeight: .infinity,
                        alignment: position.alignment(awayFrom: overlay?.spot.edge)
                    )
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: position)
    }

    /// One button in every position, so a move slides the same face instead of fading one out and
    /// another in.
    private func marker(_ position: MemoryPartnerPhotoPosition) -> some View {
        Button(action: goToPartnerPhoto) {
            HStack(spacing: PaeoniaSpacing.space2) {
                if position == .before { chevron("chevron.left") }
                face
                if position == .after { chevron("chevron.right") }
            }
            .padding(position == .here ? 0 : PaeoniaSpacing.space4)
            // A glass capsule that turns to `.identity` keeps a faint chevron after the move.
            .background(.regularMaterial.opacity(position == .here ? 0 : 1), in: .capsule)
            .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // On the same photo it only says the partner is there, and a tap opens the photo under it.
        .allowsHitTesting(position != .here)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(position == .here
            ? Text(.memoriesDetailPartnerPhotoHere(partnerName))
            : Text(.memoriesDetailPartnerPhotoGo(partnerName)))
        .accessibilityRemoveTraits(position == .here ? .isButton : [])
        .accessibilityIdentifier("memory.partnerPhotoMarker")
    }

    private var face: some View {
        PaeoniaProfilePhotoAvatar(
            mediaAssetID: partnerPhotoAssetID, name: partnerName, tint: .paeoniaPartner, size: Self.faceSize
        )
        .overlay { Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5) }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 3, y: 1)
    }

    private func chevron(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .padding(.horizontal, PaeoniaSpacing.space2)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Tells the partner which memory photo is on screen while this view is, through the presence
    /// heartbeat. Does nothing without a `PartnerPresenceModel` in the environment.
    func reportsMemoryPhoto(_ place: MemoryPhotoPlace?) -> some View {
        modifier(MemoryPhotoReporting(place: place))
    }
}

private struct MemoryPhotoReporting: ViewModifier {
    let place: MemoryPhotoPlace?

    @Environment(PartnerPresenceModel.self) private var presence: PartnerPresenceModel?
    @State private var isOnScreen = false
    /// What this view last told the model. Leaving clears only that, so a memory pushed over this
    /// one keeps the photo it set.
    @State private var reported: MemoryPhotoPlace?

    func body(content: Content) -> some View {
        content
            .onAppear {
                isOnScreen = true
                report(place)
            }
            .onChange(of: place) { _, place in
                if isOnScreen { report(place) }
            }
            .onDisappear {
                isOnScreen = false
                report(nil)
            }
    }

    private func report(_ next: MemoryPhotoPlace?) {
        guard let presence else { return }
        if next != nil || presence.memoryPhoto == reported { presence.memoryPhoto = next }
        reported = next
    }
}
