import SwiftUI

/// The letter's paper as it grows out of the envelope into the letter page's card. At 0 it
/// is the paper in the pocket (`PaeoniaEnvelopeLetter`, filling `from`), and at 1 it is the
/// card behind `MailLetterPage` (filling `to`), so the page can fade in on top of it with no
/// seam. Both rects are in the coordinates of the view it overlays.
///
/// Use it as an insertion transition, so `progress` animates from 0 to 1 when it appears.
struct MailUnfoldingPaper: ViewModifier, Animatable {
    var progress: CGFloat
    let from: CGRect
    let to: CGRect

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let rect = CGRect(
            x: from.minX + (to.minX - from.minX) * progress,
            y: from.minY + (to.minY - from.minY) * progress,
            width: from.width + (to.width - from.width) * progress,
            height: from.height + (to.height - from.height) * progress
        )
        let paperRadius = from.width * 0.06
        // It stays paper for the first part of the growth and takes the card's color late,
        // since the colors halfway between read as grey.
        let ink = min(1, max(0, (progress - 0.45) / 0.45))
        content.overlay(alignment: .topLeading) {
            RoundedRectangle(
                cornerRadius: paperRadius + (PaeoniaRadius.standard - paperRadius) * progress,
                style: .continuous
            )
            .fill(Color.paeoniaEnvelopePaper.mix(with: .paeoniaBackgroundSecondary, by: ink))
            .overlay(alignment: .top) {
                // The heart from the paper in the pocket, gone early in the growth.
                Image(systemName: "heart.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(PaeoniaPalette.pink)
                    .frame(width: from.width * 0.17)
                    .padding(.top, from.height * 0.16)
                    .opacity(max(0, 1 - progress * 3))
            }
            .shadow(
                color: .paeoniaShadow.paeoniaShade(.subtle).opacity(1 - progress),
                radius: from.width * 0.03, y: from.width * 0.015
            )
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Grows in from the paper when inserted, and goes at once when removed, which happens
    /// only once the page covers it.
    static func transition(from: CGRect, to: CGRect) -> AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: MailUnfoldingPaper(progress: 0, from: from, to: to),
                identity: MailUnfoldingPaper(progress: 1, from: from, to: to)
            ),
            removal: .identity
        )
    }
}
