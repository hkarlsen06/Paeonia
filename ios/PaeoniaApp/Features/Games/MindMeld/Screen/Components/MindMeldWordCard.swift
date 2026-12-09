import SwiftUI

/// One Mind Meld word card. Face down it shows the petal mark. Face up it shows
/// the word in capitals. The flip is a turn around the vertical axis, driven by
/// `isFaceUp` and the animation of the change, so the caller sets the timing.
/// With Reduce Motion the card cross-fades instead of turning.
struct MindMeldWordCard: View {
    enum Tone: Equatable {
        /// A quiet border.
        case plain
        /// A gold border, for words that are almost the same.
        case near
        /// A green border and a small petal mark, for a meld.
        case success
    }

    /// Nil is fine while the card is face down.
    let word: String?
    let isFaceUp: Bool
    /// What VoiceOver reads while the card is face down. Face up it reads the word.
    let faceDownLabel: LocalizedStringResource
    var tone: Tone = .plain
    /// Shows a lock on a face-up card, for the word this person has locked in.
    var isLocked = false
    /// The petal mark in its disc on the back. Off when something else sits in the middle.
    var showsBackMark = true
    var maxWidth: CGFloat = 160

    private static let aspectRatio: CGFloat = 0.8
    private static let radius = PaeoniaRadius.radius20
    private static let minimumCardHeight: CGFloat = 150

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The card is at least this tall, and grows with the text size.
    @ScaledMetric(relativeTo: .title2) private var minimumHeight = Self.minimumCardHeight

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibleCard
            } else {
                // The invisible base keeps the faces at the card's aspect ratio.
                Color.clear
                    .aspectRatio(Self.aspectRatio, contentMode: .fit)
                    .frame(minHeight: minimumHeight)
                    .overlay { faces }
            }
        }
        .frame(maxWidth: maxWidth)
        .shadow(color: shadowColor.paeoniaShade(.soft), radius: 18, y: 8)
        .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 10, y: 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// Full-width cards let the word wrap at the person's chosen reading size.
    private var accessibleCard: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if isFaceUp {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(PaeoniaTypography.caption.weight(.bold))
                        .foregroundStyle(.paeoniaOrnament)
                        .accessibilityHidden(true)
                }
                Text(verbatim: (word ?? "").localizedUppercase)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else if showsBackMark {
                MindMeldPetalMark()
                    .frame(width: 30, height: 30)
                    .foregroundStyle(.paeoniaOrnament)
            }
        }
        .padding(PaeoniaSpacing.space24)
        .frame(maxWidth: .infinity, minHeight: Self.minimumCardHeight)
        .background(isFaceUp ? Color.paeoniaSurfacePrimary : .paeoniaSurfaceSecondary, in: shape)
        .overlay { border }
        .animation(PaeoniaMotion.stateChange, value: isFaceUp)
    }

    // MARK: Faces

    @ViewBuilder
    private var faces: some View {
        if reduceMotion {
            ZStack {
                back.opacity(isFaceUp ? 0 : 1)
                front.opacity(isFaceUp ? 1 : 0)
            }
            .animation(PaeoniaMotion.stateChange, value: isFaceUp)
        } else {
            MindMeldCardFlip(angle: isFaceUp ? 180 : 0, back: back, front: front)
        }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
    }

    private var back: some View {
        ZStack {
            shape.fill(.paeoniaSurfaceSecondary)
            MindMeldCardPattern()
                .clipShape(shape)
            // A thin inner frame, like the back of a playing card.
            RoundedRectangle(cornerRadius: Self.radius - PaeoniaSpacing.space8, style: .continuous)
                .strokeBorder(PaeoniaPalette.petalLight.paeoniaShade(.subtle), lineWidth: PaeoniaRadius.strokeHairline)
                .padding(PaeoniaSpacing.space8)
            if showsBackMark {
                Circle()
                    .fill(PaeoniaPalette.petalLight.paeoniaShade(.subtle))
                    .overlay(
                        Circle().strokeBorder(
                            PaeoniaPalette.petalLight.paeoniaShade(.soft),
                            lineWidth: PaeoniaRadius.strokeHairline
                        )
                    )
                    .frame(width: 56, height: 56)
                MindMeldPetalMark()
                    .frame(width: 30, height: 30)
                    .foregroundStyle(PaeoniaPalette.petalLight.paeoniaShade(.strong))
            }
        }
        .overlay { border }
    }

    private var front: some View {
        ZStack {
            shape.fill(.paeoniaSurfacePrimary)
            // A little light from the top gives the card some depth.
            shape.fill(LinearGradient(
                colors: [Color.paeoniaTextPrimary.paeoniaShade(.faint), .clear],
                startPoint: .top,
                endPoint: .center
            ))
            Text(verbatim: (word ?? "").localizedUppercase)
                .font(PaeoniaTypography.title)
                .tracking(0.6)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.5)
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space24)
        }
        .overlay(alignment: .top) {
            if tone == .success {
                MindMeldPetalMark()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(.paeoniaSuccess)
                    .padding(.top, PaeoniaSpacing.space12)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isLocked {
                Image(systemName: "lock.fill")
                    .font(PaeoniaTypography.caption.weight(.bold))
                    .foregroundStyle(.paeoniaOrnament)
                    .padding(PaeoniaSpacing.space8)
                    .background(Color.paeoniaOrnament.paeoniaShade(.subtle), in: Circle())
                    .padding(PaeoniaSpacing.space8)
                    .accessibilityHidden(true)
            }
        }
        .overlay { border }
    }

    private var border: some View {
        shape
            .strokeBorder(
                borderColor,
                lineWidth: tone == .plain ? PaeoniaRadius.strokeDefault : PaeoniaRadius.strokeEmphasis
            )
            .animation(PaeoniaMotion.stateChange, value: tone)
            .allowsHitTesting(false)
    }

    private var borderColor: Color {
        switch tone {
        case .plain: .paeoniaBorder
        case .near: .paeoniaCelebration
        case .success: .paeoniaSuccess
        }
    }

    private var shadowColor: Color {
        switch tone {
        case .plain: PaeoniaPalette.petalLight
        case .near: .paeoniaCelebration
        case .success: .paeoniaSuccess
        }
    }

    // MARK: Accessibility

    private var accessibilityText: Text {
        isFaceUp ? Text(verbatim: (word ?? "").localizedUppercase) : Text(faceDownLabel)
    }
}

/// The two faces on a turning card. Up to 90 degrees the back shows, after that
/// the front. The front is turned a half circle first, so its text is never mirrored.
private struct MindMeldCardFlip<Back: View, Front: View>: View, Animatable {
    /// 0 for face down, 180 for face up.
    var angle: Double
    let back: Back
    let front: Front

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        ZStack {
            back.opacity(angle < 90 ? 1 : 0)
            front
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                .opacity(angle < 90 ? 0 : 1)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }
}

/// A faint lattice of tiny petals on the back of a card.
private struct MindMeldCardPattern: View {
    private static let spacing: CGFloat = 22
    private static let markSize: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            let petal = MindMeldPetalShape()
            let tint = GraphicsContext.Shading.color(PaeoniaPalette.petalLight.paeoniaShade(.faint))
            var row = 0
            var y = Self.spacing / 2
            while y < size.height {
                var x = Self.spacing / 2 + (row.isMultiple(of: 2) ? 0 : Self.spacing / 2)
                while x < size.width {
                    let rect = CGRect(
                        x: x - Self.markSize / 2,
                        y: y - Self.markSize / 2,
                        width: Self.markSize,
                        height: Self.markSize
                    )
                    context.fill(petal.path(in: rect), with: tint)
                    x += Self.spacing
                }
                y += Self.spacing
                row += 1
            }
        }
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("States") {
    @Previewable @State var isFaceUp = false
    let hidden = LocalizedStringResource.mindMeldRevealCardFacedownA11Y("Robin")
    VStack(spacing: PaeoniaSpacing.space24) {
        HStack(spacing: PaeoniaSpacing.space24) {
            MindMeldWordCard(word: "Ocean", isFaceUp: isFaceUp, faceDownLabel: hidden)
            MindMeldWordCard(word: "Ice cream", isFaceUp: true, faceDownLabel: hidden, isLocked: true)
        }
        HStack(spacing: PaeoniaSpacing.space24) {
            MindMeldWordCard(word: "Oceans", isFaceUp: true, faceDownLabel: hidden, tone: .near)
            MindMeldWordCard(word: "Fish", isFaceUp: true, faceDownLabel: hidden, tone: .success)
        }
        Button {
            withAnimation(.spring(duration: 0.4, bounce: 0.14)) { isFaceUp.toggle() }
        } label: {
            Text(verbatim: "Flip")
        }
    }
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.paeoniaBackgroundSecondary)
    .preferredColorScheme(.dark)
}
#endif
