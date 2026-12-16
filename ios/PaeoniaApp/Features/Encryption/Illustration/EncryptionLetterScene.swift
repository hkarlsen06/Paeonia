import SwiftUI

/// Where the example's note is. Each field animates on its own, so the screen
/// changes them one after another to tell the story (`EncryptionIllustrationView`).
struct EncryptionLetterPose: Equatable {
    /// 0 shows the note and the photo, 1 their ciphertext.
    var scramble = 0.0
    var letterInside = false
    var flapOpen = true
    /// The open flap has folded past upright, so the letter can show in front of it.
    var flapBehind = true
    var sealOn = false
    var sealBroken = false
    /// Counts every key tried, so a key flies to the seal each time. It never goes
    /// back down, because a change of the count starts the flight.
    var attempts = 0
    var lastKeyMatched = false

    /// The note out of its open envelope, ready to seal.
    mutating func unseal() {
        let attempts = attempts
        self = Self()
        self.attempts = attempts
    }
}

/// The example as an object: the note and the photo on a sheet of paper in the
/// daily card's envelope. What the paper shows is real: the bundled photo and note,
/// and their ciphertext once sealed.
struct EncryptionLetterScene: View {
    let pose: EncryptionLetterPose
    let note: String
    let photo: UIImage?
    /// Empty until the example is sealed.
    let noteCipher: String
    let photoCipher: Data
    var maxHeight: CGFloat = .infinity

    var body: some View {
        EncryptionEnvelopeScene(pose: pose, maxHeight: maxHeight) { size in
            paper(side: size.width)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(
            Text(pose.letterInside ? .encryptionIllustrationEnvelope : .encryptionIllustrationFlower)
        )
        .accessibilityValue(pose.letterInside ? Text(verbatim: "") : Text(verbatim: note))
    }

    private func paper(side: CGFloat) -> some View {
        VStack(spacing: side * 0.05) {
            EncryptionByteMosaic(bytes: photoCipher, photo: photo, progress: pose.scramble)
                .frame(width: side * 0.4, height: side * 0.4)
                .background(PaeoniaPalette.petalMist, in: .rect(cornerRadius: side * 0.04, style: .continuous))
                .clipShape(.rect(cornerRadius: side * 0.04, style: .continuous))
            EncryptionScrambleText(
                plain: note, cipher: noteCipher, progress: pose.scramble,
                plainFont: .system(size: side * 0.095, weight: .semibold, design: .serif),
                cipherFont: .system(size: side * 0.066, weight: .medium, design: .monospaced),
                plainInk: PaeoniaPalette.plumDeep, cipherInk: PaeoniaPalette.petalWarm
            )
            .multilineTextAlignment(.center)
            .lineLimit(3)
            .minimumScaleFactor(0.6)
        }
        .padding(side * 0.07)
    }
}

/// A sheet of paper in the daily card's envelope, sealed with its pink wax seal.
/// The pose slides the paper in, closes the flap and drops the seal on.
struct EncryptionEnvelopeScene<Paper: View>: View {
    let pose: EncryptionLetterPose
    /// The paper's height as a share of its width.
    var paperAspect: CGFloat = 1
    var maxEnvelopeWidth: CGFloat = 300
    /// The envelope shrinks so the whole scene fits.
    var maxHeight: CGFloat = .infinity
    /// What is on the paper, given the paper's size.
    @ViewBuilder let paper: (CGSize) -> Paper

    @State private var width: CGFloat = 320
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var envelopeWidth: CGFloat {
        min(width * 0.72, maxEnvelopeWidth, (maxHeight - PaeoniaSpacing.space24) / heightPerWidth)
    }
    private var envelopeHeight: CGFloat { envelopeWidth / PaeoniaEnvelopeLayer.aspect }
    private var paperSize: CGSize {
        CGSize(width: envelopeWidth * 0.8, height: envelopeWidth * 0.8 * paperAspect)
    }
    /// Room for the open envelope, whose flap and paper reach above its frame. The flap
    /// folds back 0.63 of the envelope's height. The closed envelope keeps this room, so
    /// what sits below the scene stays still while the story plays.
    private var sceneHeight: CGFloat { envelopeWidth * heightPerWidth + PaeoniaSpacing.space24 }

    /// The open envelope's reach for each point of its width: the paper standing out of
    /// it, or the folded-back flap, whichever is taller.
    private var heightPerWidth: CGFloat {
        let aspect = PaeoniaEnvelopeLayer.aspect
        return max(0.4 / aspect + 0.8 * paperAspect, 1.63 / aspect)
    }

    var body: some View {
        envelope
            .frame(maxWidth: .infinity)
            .frame(height: sceneHeight, alignment: .bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var envelope: some View {
        PaeoniaEnvelope(width: envelopeWidth, isOpen: pose.flapOpen, isFlapBehind: pose.flapBehind) {
            // Inside, the paper shrinks into the pocket, its foot hidden above the
            // envelope's bottom edge.
            sheet
                .scaleEffect(pose.letterInside ? 0.55 : 1)
                .offset(y: pose.letterInside ? envelopeHeight * 0.05 : envelopeHeight * 0.1 - paperSize.height / 2)
        }
        .overlay(alignment: .topLeading) { seal }
        .background(alignment: .bottom) { floorShadow }
        .modifier(EncryptionKeyAttempt(
            attempts: pose.attempts, matched: pose.lastKeyMatched, envelopeWidth: envelopeWidth,
            sealPoint: sealPoint, enabled: !reduceMotion
        ))
    }

    private var sheet: some View {
        let size = paperSize
        return paper(size)
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color.paeoniaEnvelopePaper, in: .rect(cornerRadius: size.width * 0.05, style: .continuous))
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: size.width * 0.03, y: size.width * 0.015)
    }

    /// On the tip of the closed flap, where the daily card measured it. It drops in
    /// from larger and settles, and when it breaks it lifts, turns and fades.
    private var seal: some View {
        Image(.homeWaxSealPink)
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
            .frame(width: envelopeWidth * 0.27)
            .background {
                Circle()
                    .fill(RadialGradient(
                        colors: [PaeoniaPalette.gold.paeoniaShade(.medium), .clear],
                        center: .center, startRadius: 0, endRadius: envelopeWidth * 0.3
                    ))
                    .frame(width: envelopeWidth * 0.6, height: envelopeWidth * 0.6)
                    .blendMode(.screen)
            }
            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 6, y: 4)
            .scaleEffect(pose.sealBroken ? 1.4 : (pose.sealOn ? 1 : 1.6))
            .rotationEffect(.degrees(pose.sealBroken ? 24 : 0))
            .offset(y: pose.sealBroken ? -envelopeHeight * 0.6 : 0)
            .opacity(pose.sealOn && !pose.sealBroken ? 1 : 0)
            .position(sealPoint)
    }

    private var sealPoint: CGPoint {
        CGPoint(x: envelopeWidth * 0.495, y: envelopeHeight * 0.614)
    }

    private var floorShadow: some View {
        Ellipse()
            .fill(Color.paeoniaShadow.paeoniaShade(.medium))
            .frame(width: envelopeWidth * 0.8, height: envelopeHeight * 0.12)
            .blur(radius: 10)
            .offset(y: envelopeHeight * 0.05)
    }
}

/// A key flies to the seal each time one is tried. The right one turns in it. A
/// different one bounces off, and the envelope shakes.
private struct EncryptionKeyAttempt: ViewModifier {
    let attempts: Int
    let matched: Bool
    let envelopeWidth: CGFloat
    let sealPoint: CGPoint
    let enabled: Bool

    private struct Flight {
        var x: CGFloat = 0
        var y: CGFloat = 0
        /// Tilt on the screen, as the key swings toward the seal or away.
        var tilt = 0.0
        /// Turn about the key's own length, as in a lock.
        var turn = 0.0
        var opacity = 0.0
        var shake: CGFloat = 0
    }

    func body(content: Content) -> some View {
        if enabled {
            content
                .keyframeAnimator(initialValue: Flight(), trigger: attempts) { view, flight in
                    view
                        .offset(x: flight.shake)
                        .overlay(alignment: .topLeading) { key(flight) }
                } keyframes: { _ in
                    flight
                }
        } else {
            content
        }
    }

    private nonisolated func key(_ flight: Flight) -> some View {
        Image(systemName: "key.horizontal.fill")
            .font(.system(size: envelopeWidth * 0.13, weight: .semibold))
            .foregroundStyle(matched ? PaeoniaPalette.gold : PaeoniaPalette.lavender)
            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 4, y: 2)
            .rotation3DEffect(.degrees(flight.turn), axis: (x: 1, y: 0, z: 0))
            .rotationEffect(.degrees(flight.tilt))
            .opacity(flight.opacity)
            .position(x: sealPoint.x + flight.x, y: sealPoint.y + flight.y)
            .accessibilityHidden(true)
    }

    private var start: (x: CGFloat, y: CGFloat) { (-envelopeWidth * 0.55, envelopeWidth * 0.2) }
    private var contact: CGFloat { -envelopeWidth * 0.17 }

    /// Both keys fly in the same way. The right one turns and fades into the seal.
    /// A different one bounces back while the envelope shakes.
    @KeyframesBuilder<Flight> private var flight: some Keyframes<Flight> {
        KeyframeTrack(\.x) {
            LinearKeyframe(start.x, duration: 0.01)
            CubicKeyframe(contact, duration: 0.32)
            if matched {
                LinearKeyframe(contact, duration: 0.01)
            } else {
                SpringKeyframe(contact - envelopeWidth * 0.16, duration: 0.4, spring: .bouncy)
            }
        }
        KeyframeTrack(\.y) {
            LinearKeyframe(start.y, duration: 0.01)
            CubicKeyframe(0, duration: 0.32)
            if matched {
                LinearKeyframe(0, duration: 0.01)
            } else {
                SpringKeyframe(envelopeWidth * 0.08, duration: 0.4, spring: .bouncy)
            }
        }
        KeyframeTrack(\.tilt) {
            LinearKeyframe(-30, duration: 0.01)
            CubicKeyframe(0, duration: 0.32)
            if matched {
                LinearKeyframe(0, duration: 0.01)
            } else {
                SpringKeyframe(-40, duration: 0.4, spring: .bouncy)
            }
        }
        KeyframeTrack(\.turn) {
            LinearKeyframe(0, duration: 0.36)
            if matched {
                CubicKeyframe(80, duration: 0.22)
            } else {
                LinearKeyframe(0, duration: 0.01)
            }
        }
        KeyframeTrack(\.opacity) {
            LinearKeyframe(1, duration: 0.12)
            LinearKeyframe(1, duration: matched ? 0.45 : 0.5)
            LinearKeyframe(0, duration: matched ? 0.15 : 0.2)
        }
        KeyframeTrack(\.shake) {
            LinearKeyframe(0, duration: 0.3)
            if matched {
                LinearKeyframe(0, duration: 0.01)
            } else {
                CubicKeyframe(-8, duration: 0.06)
                CubicKeyframe(7, duration: 0.08)
                CubicKeyframe(-4, duration: 0.08)
                CubicKeyframe(2, duration: 0.08)
                CubicKeyframe(0, duration: 0.08)
            }
        }
    }
}
