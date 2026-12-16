import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
import Vision

/// An initial invitation and an in-person check cannot substitute for each other.
nonisolated struct EncryptionPairQR: Equatable, Sendable, CustomStringConvertible {
    var description: String { "<pairing QR>" }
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

    private enum Format: Int {
        case code = 4
        case comparison = 5
        case invitation = 9

        var prefix: String {
            switch self {
            case .code: "PAEONIA PAIR CONFIRMATION V1: "
            case .comparison: "PAEONIA QR2:"
            case .invitation: "PAEONIA INVITE1:"
            }
        }

        var dataWords: Int {
            switch self {
            case .code: 64
            case .comparison: 86
            case .invitation: 182
            }
        }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let format: Format
    private let value: String
    private var message: String {
        guard format == .invitation else { return format.prefix + value }
        // Keep generic camera apps from treating it as a URL. The checksum catches
        // transcription errors. The two account commitments still establish trust.
        let body = value.replacingOccurrences(of: "://connect/", with: ",")
        let checksum = Data(SHA256.hash(data: Data(body.utf8)).prefix(9)).base64EncodedString()
        return format.prefix + checksum + body
    }

    init?(code: String) {
        let digits = code.replacingOccurrences(of: " ", with: "")
        guard digits.utf8.count == EncryptionCode.length,
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }),
              code == digits || code == EncryptionCode.grouped(digits) else { return nil }
        format = .code
        value = digits
    }

    init?(payload: String) {
        guard PartnerScan.decode(payload) != nil else { return nil }
        format = .comparison
        value = payload
    }

    init?(invitation: String) {
        guard invitation.utf8.count <= 152, let url = URL(string: invitation),
              url.absoluteString == invitation, (try? PrivatePairingInvitation(url: url)) != nil else { return nil }
        format = .invitation
        value = invitation
        guard message.utf8.count + 2 <= format.dataWords else { return nil }
    }

    static func readInvitation(_ symbol: Symbol) -> Scan {
        guard let invitation = decode(symbol, as: .invitation) else { return .invalid }
        return .code(invitation)
    }

    func read(_ symbol: Symbol) -> Scan {
        guard format == .code, let digits = Self.decode(symbol, as: .code) else { return .invalid }
        return digits == value ? .ownCode : .code(digits)
    }

    static func read(_ symbol: Symbol, comparison: PartnerComparison) -> Scan {
        guard let payload = decode(symbol, as: .comparison) else { return .invalid }
        if comparison.isOwnQR(payload) { return .ownCode }
        guard comparison.scan(payload) != nil else { return .invalid }
        return .code(payload)
    }

    private static func decode(_ symbol: Symbol, as format: Format) -> String? {
        guard let message = symbol.message, message.hasPrefix(format.prefix),
              let descriptor = symbol.descriptor, descriptor.symbolVersion == format.rawValue,
              descriptor.errorCorrectionLevel == .levelM else { return nil }
        let value = String(message.dropFirst(format.prefix.count))
        let candidate = switch format {
        case .code: Self(code: value)
        case .comparison: Self(payload: value)
        case .invitation:
            Self(invitation: String(value.dropFirst(12)).replacingOccurrences(of: ",", with: "://connect/"))
        }
        guard let candidate, candidate.message.utf8.elementsEqual(message.utf8),
              descriptor.errorCorrectedPayload == candidate.codewords else { return nil }
        return candidate.value
    }

    private var descriptor: CIQRCodeDescriptor? {
        CIQRCodeDescriptor(
            payload: codewords, symbolVersion: format.rawValue, maskPattern: 0, errorCorrectionLevel: .levelM
        )
    }

    #if DEBUG
    var sample: Symbol { Symbol(message: message, descriptor: descriptor) }
    #endif

    func image() -> CGImage? {
        guard let descriptor else { return nil }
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
    /// corrected segment too. Versions 4, 5 and 9 use four bits for byte mode,
    /// eight for length, four zero bits and alternating pad words as needed.
    private var codewords: Data {
        let bytes = Array(message.utf8)
        let length = UInt8(bytes.count)
        var words = Data([0x40 | (length >> 4)])
        for (left, right) in zip([length] + bytes, bytes + [0]) {
            words.append((left << 4) | (right >> 4))
        }
        for index in 0..<(format.dataWords - words.count) {
            words.append(index.isMultiple(of: 2) ? 0xEC : 0x11)
        }
        return words
    }
}
