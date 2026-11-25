import SwiftUI

/// The welcome peonies on the sign-in step for joining and returning, scaled down to the
/// space they get. They never grow past their natural size, and the view never takes
/// more height than that.
struct WelcomeSignInPicture: View {
    /// `WelcomeHero`'s fixed canvas.
    private static let heroSize = CGSize(width: 330, height: 250)

    var body: some View {
        GeometryReader { proxy in
            WelcomeHero()
                .scaleEffect(min(1, proxy.size.width / Self.heroSize.width, proxy.size.height / Self.heroSize.height))
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(maxHeight: Self.heroSize.height)
    }
}

#if DEBUG
#Preview {
    WelcomeSignInPicture()
        .frame(height: 340)
        .padding()
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}
#endif
