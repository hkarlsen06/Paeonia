import SwiftUI

/// The note turning into its real ciphertext and back. At `progress` 0 it reads
/// `plain`, at 1 `cipher`. Between, each character flickers through the cipher's
/// alphabet before it settles, at its own moment, so the line dissolves rather
/// than wipes.
struct EncryptionScrambleText: View, Animatable {
    let plain: String
    let cipher: String
    var progress: Double
    let plainFont: Font
    let cipherFont: Font
    let plainInk: Color
    let cipherInk: Color

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Text(scrambled)
    }

    private var scrambled: AttributedString {
        let from = Array(plain)
        let to = Array(cipher)
        let flickerStep = Int(progress * EncryptionScramble.flickers)
        var text = AttributedString()
        for index in 0 ..< max(from.count, to.count) {
            let start = EncryptionScramble.threshold(index) * (1 - EncryptionScramble.window)
            let settled = progress >= start + EncryptionScramble.window
            let character: Character?
            if progress <= start {
                character = from[safe: index]
            } else if settled {
                character = to[safe: index]
            } else {
                character = EncryptionScramble.glyph(index, step: flickerStep)
            }
            guard let character else { continue }
            var run = AttributedString(String(character))
            let isPlain = progress <= start
            run.font = isPlain ? plainFont : cipherFont
            run.foregroundColor = isPlain ? plainInk : cipherInk
            text += run
        }
        return text
    }
}

/// The encrypted bytes as squares, one per byte, in the illustration's hues. Over
/// `photo`, the squares cover it one by one as `progress` goes from 0 to 1, in the
/// same shuffled order as the note's characters.
struct EncryptionByteMosaic: View, Animatable {
    let bytes: Data
    var photo: UIImage?
    var progress: Double = 1
    var columns = 12

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// The photo at its own shape, centered a little inside the square.
    private static func fit(_ photo: CGSize, in size: CGSize) -> CGRect {
        let box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.06, dy: size.height * 0.06)
        let scale = min(box.width / max(photo.width, 1), box.height / max(photo.height, 1))
        let fitted = CGSize(width: photo.width * scale, height: photo.height * scale)
        return CGRect(
            x: box.midX - fitted.width / 2, y: box.midY - fitted.height / 2,
            width: fitted.width, height: fitted.height
        )
    }

    var body: some View {
        Canvas { context, size in
            if let photo, progress < 1 {
                context.draw(Image(uiImage: photo), in: Self.fit(photo.size, in: size))
            }
            let rows = Int((Double(bytes.count) / Double(columns)).rounded(.up))
            let cell = CGSize(width: size.width / CGFloat(columns), height: size.height / CGFloat(max(rows, 1)))
            for (index, byte) in bytes.enumerated() {
                let start = EncryptionScramble.threshold(index) * (1 - EncryptionScramble.window)
                let shown = min(1, max(0, (progress - start) / EncryptionScramble.window))
                guard shown > 0 else { continue }
                let rect = CGRect(
                    x: CGFloat(index % columns) * cell.width, y: CGFloat(index / columns) * cell.height,
                    width: cell.width, height: cell.height
                )
                context.fill(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(Self.color(byte).opacity(shown)))
            }
        }
        .accessibilityHidden(true)
    }

    /// The low bits pick a hue and the high bits how strong it is, so the squares
    /// are as random as the bytes.
    private static func color(_ byte: UInt8) -> Color {
        let hues = [PaeoniaPalette.pink, PaeoniaPalette.lavender, PaeoniaPalette.rose, PaeoniaPalette.petalWarm]
        let shades: [PaeoniaShade] = [.soft, .medium, .strong, .dense]
        return hues[Int(byte & 0b11)].paeoniaShade(shades[Int(byte >> 6)])
    }
}

/// Shared timing for the scramble and the mosaic, so the note and the photo
/// change together.
nonisolated enum EncryptionScramble {
    /// The share of the animation each character spends flickering.
    static let window = 0.3
    /// How many different glyphs a flickering character shows over the whole animation.
    static let flickers = 36.0
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

    /// A fixed pseudo-random moment between 0 and 1 for each position.
    static func threshold(_ index: Int) -> Double {
        Double(mix(UInt64(index) &+ 0x51) % 1_000) / 1_000
    }

    static func glyph(_ index: Int, step: Int) -> Character {
        alphabet[Int(mix(UInt64(index) &* 31 &+ UInt64(step)) % UInt64(alphabet.count))]
    }

    // SplitMix64's finalizer: cheap, and different inputs scatter evenly.
    private static func mix(_ value: UInt64) -> UInt64 {
        var mixed = value &+ 0x9E37_79B9_7F4A_7C15
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
