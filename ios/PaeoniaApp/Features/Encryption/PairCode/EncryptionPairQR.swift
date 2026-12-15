import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Vision

/// A way to enter the other person's pair code. Only the existing pair check can verify it.
nonisolated struct EncryptionPairQR: Equatable, Sendable {
    struct Symbol {
        let message: String?
        let descriptor: CIQRCodeDescriptor?

        init(message: String?, descriptor: CIQRCodeDescriptor?) {
            self.message = message
            self.descriptor = descriptor
        }

        init(_ barcode: VNBarcodeObservation) {
            self.init(
                message: barcode.payloadStringValue,
                descriptor: barcode.symbology == .qr ? barcode.barcodeDescriptor as? CIQRCodeDescriptor : nil
            )
        }
    }

    enum Scan: Equatable {
        case code(String)
        case ownCode
        case invalid
    }

    private static let prefix = "PAEONIA PAIR CONFIRMATION V1: "
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let digits: String

    init?(code: String) {
        let digits = code.replacingOccurrences(of: " ", with: "")
        guard digits.utf8.count == EncryptionCode.length,
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }),
              code == digits || code == EncryptionCode.grouped(digits) else { return nil }
        self.digits = digits
    }

    func read(_ symbol: Symbol) -> Scan {
        guard let message = symbol.message,
              message.hasPrefix(Self.prefix),
              let other = Self(code: String(message.dropFirst(Self.prefix.count))),
              message == Self.prefix + other.digits,
              let descriptor = symbol.descriptor,
              descriptor.symbolVersion == 4, descriptor.errorCorrectionLevel == .levelM,
              descriptor.errorCorrectedPayload == other.codewords else { return .invalid }
        return other == self ? .ownCode : .code(other.digits)
    }

    func image() -> CGImage? {
        guard let descriptor = CIQRCodeDescriptor(
            payload: codewords, symbolVersion: 4, maskPattern: 0, errorCorrectionLevel: .levelM
        ) else { return nil }
        let generator = CIFilter.barcodeGenerator()
        generator.barcodeDescriptor = descriptor
        guard let symbol = generator.outputImage else { return nil }
        let pixelsPerModule: CGFloat = 12
        let border = 4 * pixelsPerModule
        let pixels = symbol.transformed(by: CGAffineTransform(scaleX: pixelsPerModule, y: pixelsPerModule))
        let extent = pixels.extent.insetBy(dx: -border, dy: -border)
        return Self.context.createCGImage(pixels.composited(over: CIImage(color: .white)), from: extent)
    }

    /// Vision can omit a NUL and the bytes after it from the decoded text. Compare the whole
    /// corrected QR segment too. Our 62 ASCII bytes fill a version 4-M symbol exactly, with
    /// four bits for byte mode, eight for length and four zero bits to end the message.
    private var codewords: Data {
        let bytes = Array((Self.prefix + digits).utf8)
        let length = UInt8(bytes.count)
        var words = Data([0x40 | (length >> 4)])
        for (left, right) in zip([length] + bytes, bytes + [0]) {
            words.append((left << 4) | (right >> 4))
        }
        return words
    }
}
