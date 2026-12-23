import SwiftUI

/// Shown once per phone when the couple has answered every question they kept in a
/// topic. A moment over the topic, not a badge: the answers stay there to read.
struct TopicFinishedView: View {
    let topic: TopicSummary
    let onDone: () -> Void

    @Environment(\.petalShower) private var petalShower

    var body: some View {
        ZStack {
            Color.paeoniaBackgroundSecondary.paeoniaShade(.dense)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: PaeoniaSpacing.space16) {
                    TopicArtwork(topicKey: topic.id, height: 120)

                    Text(.topicsFinishedTitle(topic.title))
                        .font(PaeoniaTypography.collectionHeroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    Button(action: onDone) {
                        Text(.topicsFinishedButton)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .padding(.top, PaeoniaSpacing.space8)
                }
                .padding(.horizontal, PaeoniaSpacing.space32)
                .padding(.vertical, PaeoniaSpacing.space16)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
        // Waits for the view to fade in over the topic.
        .onAppear { petalShower(seed: "topic.\(topic.id)", after: 0.25) }
        .onDisappear { petalShower.cancel(seed: "topic.\(topic.id)") }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}
