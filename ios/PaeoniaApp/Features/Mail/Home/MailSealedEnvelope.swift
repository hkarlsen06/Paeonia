import SwiftUI

/// A letter that waits to be opened. It is the envelope on today's question with the pink wax seal on
/// the tip of its flap, at the spot measured for `DailyPromptSealedEnvelope`. A letter to open when a
/// moment comes has the lavender seal, since pink marks what waits for the person now.
struct MailSealedEnvelope: View {
    let width: CGFloat
    var isForLater = false

    var body: some View {
        let height = width / PaeoniaEnvelopeLayer.aspect
        Image(.homeEnvelopeSealed)
            .resizable()
            .accessibilityHidden(true)
            .frame(width: width, height: height)
            .overlay(alignment: .topLeading) {
                Image(isForLater ? .homeWaxSealLavender : .homeWaxSealPink)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: width * 0.27)
                    .position(x: width * 0.495, y: height * 0.614)
            }
    }
}
