import SwiftUI

/// The round's photo with where and when it was taken over its lower edge, as the
/// reveal and "Our guesses" show it once the spot is known.
struct GuessMySpotPhotoCaption: View {
    let image: UIImage?
    let placeName: String?
    let takenOn: String?
    var height: CGFloat = 180

    var body: some View {
        // The caption can make a short photo taller for a long place name.
        ZStack(alignment: .bottomLeading) {
            Color.clear.frame(height: height)
            if placeName != nil || takenOn != nil {
                caption.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .accessibilityIgnoresInvertColors()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(.paeoniaSurfacePrimary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous))
        .accessibilityIdentifier("guessMySpot.photoCaption")
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let placeName {
                Text(verbatim: placeName)
                    .font(PaeoniaTypography.bodyEmphasis)
            }
            if let date = GuessMySpotText.takenOn(takenOn) {
                Text(verbatim: date)
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.leading)
        // A bright sky or sea can sit right behind the words, so they carry their own
        // shadow on top of the scrim.
        .shadow(color: .paeoniaShadow.paeoniaShade(.strong), radius: 3, y: 1)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.top, PaeoniaSpacing.space32)
        .padding(.bottom, PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The scrim is already dark where the text starts, not only at the photo's edge.
        .background(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.45), location: 0.4),
                    .init(color: .black.opacity(0.75), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .accessibilityElement(children: .combine)
    }
}
