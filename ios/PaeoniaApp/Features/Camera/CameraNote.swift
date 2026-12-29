import SwiftUI

/// What the camera tab says for a moment about a photo or video that just left the editor.
enum CameraNote: Equatable {
    /// The names of the places, as "Send to" lists them.
    case sending(to: [String])
    /// It waits on the phone, and sends by itself later.
    case offline
    case savingToMemories

    /// More places than this show as a number.
    private static let namedPlaces = 2

    var text: LocalizedStringResource {
        switch self {
        case let .sending(places):
            if places.count > Self.namedPlaces {
                .cameraSentPlaces(places.count)
            } else {
                .cameraSentSending(places.formatted(.list(type: .and)))
            }
        case .offline: .cameraSentOffline
        case .savingToMemories: .cameraSentMemories
        }
    }

    var systemImage: String {
        switch self {
        case .sending: "paperplane.fill"
        case .offline: "clock"
        case .savingToMemories: MainTab.memories.systemImage
        }
    }
}

/// A small line just above the camera's bottom buttons. It goes by itself and lets every touch through.
/// `CameraTabModel.say` reads it to VoiceOver, once.
struct CameraNoteView: View {
    let note: CameraNote

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: note.systemImage)
            Text(note.text)
                // With large text every place it went still shows.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .multilineTextAlignment(.leading)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space8)
        // Tinted as the call's bubble is, so the words show over a bright picture.
        .paeoniaGlassEffect(
            .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)), in: .rect(cornerRadius: PaeoniaSpacing.space24)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Puts the note above whatever the camera or its editor has at the bottom.
struct CameraNoteLayer: ViewModifier {
    let note: CameraNote?

    @State private var controlsTop: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(PaeoniaBannerBottomEdgeKey.self) { controlsTop = $0 }
            .overlay {
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    if let note, let controlsTop {
                        CameraNoteView(note: note)
                            .padding(.horizontal, PaeoniaSpacing.space16)
                            .padding(.bottom, max(0, frame.maxY - controlsTop) + PaeoniaSpacing.space12)
                            .frame(width: frame.width, height: frame.height, alignment: .bottom)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
            }
            .animation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange, value: note)
    }
}
