import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI
import Testing
import Vision
@testable import PaeoniaApp

struct EncryptionPairQRTests {
    private let ownCode = "0123456789ABCDEF0123456789ABCDEF"
    private let otherCode = "FEDCBA9876543210FEDCBA9876543210"

    @Test func bothDirectionsSurviveAnImageAndTheRealPairCheck() throws {
        let alice = try PersonalArchive.fresh(userID: UUID()).account
        let bob = try PersonalArchive.fresh(userID: UUID()).account
        let couple = UUID()
        let first = VerifiedPair(coupleID: couple, own: alice, peer: bob, epochs: [])
        let second = VerifiedPair(coupleID: couple, own: bob, peer: alice, epochs: [])
        for pair in [first, second] {
            let local = try pair.code(from: pair.own.userID)
            let remote = try pair.code(from: pair.peer.userID)
            let reader = try #require(EncryptionPairQR(code: local))
            let observation = try scan(remote)
            let expected = remote.replacingOccurrences(of: " ", with: "")
            #expect(observation.message == "PAEONIA PAIR CONFIRMATION V1: " + expected)
            #expect(reader.read(try scan(local)) == .ownCode)
            guard case let .code(scanned) = reader.read(observation) else {
                Issue.record("The other phone's code did not decode.")
                return
            }
            #expect(scanned == expected)
            try pair.confirm(scanned)
            let different = VerifiedPair(coupleID: UUID(), own: pair.own, peer: pair.peer, epochs: [])
            let replacement = try PersonalArchive.fresh(userID: pair.peer.userID, replacing: pair.peer).account
            let updated = VerifiedPair(coupleID: couple, own: pair.own, peer: replacement, epochs: [])
            // A different agreement between the same keys retains these fingerprints.
            // The separate epoch signatures still have to match the relationship.
            try different.confirm(scanned)
            #expect(throws: ContentProtectionError.unverified) { try updated.confirm(scanned) }
        }
    }

    @Test func malformedDisplayCodesAreNeverRepairedOrTruncated() {
        for malformed in [
            "", String(ownCode.dropLast()), ownCode + "A", ownCode.lowercased(), " " + ownCode,
            ownCode.replacingOccurrences(of: "0", with: "O"), ownCode.replacingOccurrences(of: "1", with: "１"),
        ] {
            #expect(EncryptionPairQR(code: malformed) == nil)
        }
    }

    @Test func otherPurposesVersionsAndHiddenBytesCannotFillTheField() throws {
        let reader = try #require(EncryptionPairQR(code: ownCode))
        let prefix = "PAEONIA PAIR CONFIRMATION V1: "
        for text in [
            otherCode, TransferCode().display, "PAEONIA DEVICE APPROVAL V1: " + otherCode,
            "https://example.invalid/" + otherCode, "PAEONIA PAIR CONFIRMATION V2: " + otherCode,
            prefix + otherCode.dropLast(), prefix + otherCode + "A", prefix + otherCode.lowercased(),
            prefix + EncryptionCode.grouped(otherCode), prefix + otherCode + "\0x",
        ] {
            let observation = try unrelatedQR(text)
            #expect(reader.read(observation) == .invalid)
        }
    }

    @Test func onlyTheOtherPhoneReadsTheCurrentComparisonInEitherDirection() throws {
        let (first, second) = try comparisons()
        let legacy = try #require(EncryptionPairQR(code: ownCode))
        for (reader, writer) in [(first, second), (second, first)] {
            let payload = writer.makeQR()
            let symbol = try scan(payload: payload)
            #expect(symbol.message == "PAEONIA QR2:" + payload)
            #expect(EncryptionPairQR.read(symbol, comparison: reader) == .code(payload))
            #expect(EncryptionPairQR.read(symbol, comparison: writer) == .ownCode)
            #expect(legacy.read(symbol) == .invalid)
        }
        #expect(try EncryptionPairQR.read(scan(otherCode), comparison: first) == .invalid)
        let expired = second.makeQR(now: Date(timeIntervalSinceNow: -600))
        #expect(try EncryptionPairQR.read(scan(payload: expired), comparison: first) == .invalid)
        let (_, stranger) = try comparisons()
        #expect(try EncryptionPairQR.read(scan(payload: stranger.makeQR()), comparison: first) == .invalid)
    }

    @Test func malformedComparisonPayloadsCannotBeDisplayed() {
        let canonical = Data(repeating: 0, count: 52).base64EncodedString()
        for malformed in [
            "", String(canonical.dropLast()), canonical + "=", canonical + "\0",
            String(canonical.dropLast(3)) + "B==", Data(repeating: 0, count: 53).base64EncodedString(),
            String(canonical.dropFirst()) + " ", "PAEONIA QR2:" + canonical,
        ] {
            #expect(EncryptionPairQR(payload: malformed) == nil)
        }
    }

    @Test func visibleComparisonTextMustMatchTheEntireSymbol() throws {
        let (reader, writer) = try comparisons()
        let payload = writer.makeQR()
        let symbol = try scan(payload: payload)
        let text = try #require(symbol.message)
        let other = try scan(payload: writer.makeQR())
        let hidden = try unrelatedQR(text + "\0x")
        let lowCorrection = try unrelatedQR(text, correction: "L")
        for descriptor in [nil, other.descriptor, hidden.descriptor, lowCorrection.descriptor] {
            let truncated = EncryptionPairQR.Symbol(message: text, descriptor: descriptor)
            #expect(EncryptionPairQR.read(truncated, comparison: reader) == .invalid)
        }
        for message in [payload, "PAEONIA QR3:" + payload, text + "\0", text + " "] {
            let altered = EncryptionPairQR.Symbol(message: message, descriptor: symbol.descriptor)
            #expect(EncryptionPairQR.read(altered, comparison: reader) == .invalid)
        }
    }
}

extension EncryptionPairQRTests {
    @MainActor
    @Test func unsupportedDevicesNeverAskForAccess() async throws {
        let (own, _) = try comparisons()
        let camera = Camera()
        camera.isSupported = false
        let scanner = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        scanner.sceneChanged(to: .active)
        await scanner.requestCamera()
        guard case .problem(.unavailable) = scanner.phase else {
            Issue.record("Expected a comparison on a call when scanning is unavailable.")
            return
        }
        #expect(!scanner.canRetry)
        scanner.retry()
        scanner.start()
        #expect(camera.authorizations == 0)
        #expect(!camera.running)
    }

    @MainActor
    @Test func denialOrDismissalWhileAskingKeepsTheCameraOff() async throws {
        let (own, _) = try comparisons()
        let camera = Camera()
        camera.permission = { false }
        let session = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        session.sceneChanged(to: .active)
        await session.requestCamera()
        session.start()
        guard case .problem(.denied) = session.phase else {
            Issue.record("Expected a comparison on a call after denial.")
            return
        }
        #expect(!session.canRetry)
        session.retry()
        session.start()
        #expect(!camera.running)
        let next = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        next.sceneChanged(to: .active)
        camera.permission = { [weak next] in
            next?.close()
            return true
        }
        await next.requestCamera()
        next.start()
        #expect(next.isClosed)
        #expect(!camera.running)
    }

    @MainActor
    @Test(arguments: [true, false])
    func aScanWaitsForAnActiveSceneAndStopsBeforeReturningOneCode(grantFirst: Bool) async throws {
        let (own, partner) = try comparisons()
        let camera = Camera()
        var entered: [String] = []
        let session = EncryptionPairQRSession(comparison: own, camera: camera) { code in
            #expect(!camera.running)
            entered.append(code)
        }
        camera.permission = { [weak session] in
            if !grantFirst { session?.sceneChanged(to: .inactive) }
            return true
        }
        session.sceneChanged(to: .active)
        #expect(!session.shouldPresent)
        await session.requestCamera()
        #expect(!camera.running)
        if grantFirst { session.sceneChanged(to: .inactive) }
        session.start()
        #expect(!camera.running)
        session.sceneChanged(to: .active)
        #expect(session.shouldPresent)
        session.start()
        #expect(camera.authorizations == 1)
        #expect(camera.running)
        let frame = try #require(camera.frame)
        let payload = partner.makeQR()
        let other = try scan(payload: payload)
        frame(other)
        frame(other)
        #expect(entered == [payload])
        #expect(session.isClosed)
    }

    @MainActor
    @Test(arguments: [true, false])
    func cancelledOrBackgroundedPermissionCannotReopenTheScanner(cancel: Bool) async throws {
        let (own, _) = try comparisons()
        let camera = Camera()
        let session = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        session.sceneChanged(to: .active)
        camera.permission = { [weak session] in
            if cancel {
                withUnsafeCurrentTask { $0?.cancel() }
            } else {
                session?.sceneChanged(to: .background)
            }
            return true
        }
        await Task { await session.requestCamera() }.value
        session.sceneChanged(to: .active)
        session.start()
        #expect(session.isClosed)
        #expect(!session.shouldPresent)
        #expect(!camera.running)
    }

    @MainActor
    @Test func ambiguousOwnAndInterruptedScansDiscardLateFrames() async throws {
        let (own, partner) = try comparisons()
        let camera = Camera()
        let session = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        session.sceneChanged(to: .active)
        await session.requestCamera()
        session.start()
        let other = try scan(payload: partner.makeQR())
        let ambiguous = try #require(camera.frame)
        ambiguous(nil)
        #expect(!camera.running)
        guard case .problem(.invalid) = session.phase else {
            Issue.record("Expected an invalid code.")
            return
        }
        #expect(session.canRetry)
        ambiguous(other)
        session.retry()
        session.start()
        let ownFrame = try #require(camera.frame)
        ambiguous(other)
        #expect(camera.running)
        ownFrame(try scan(payload: own.makeQR()))
        #expect(!camera.running)
        guard case .problem(.ownCode) = session.phase else {
            Issue.record("Expected this phone's code.")
            return
        }
        #expect(session.canRetry)
        session.retry()
        session.start()
        let interrupted = try #require(camera.frame)
        session.sceneChanged(to: .inactive)
        session.sceneChanged(to: .active)
        interrupted(other)
        #expect(!camera.running)
        #expect(session.isClosed)
    }

    @MainActor
    @Test func scannerFailuresAllowComparisonAndCannotInterruptANewAttempt() async throws {
        let (own, partner) = try comparisons()
        let camera = Camera()
        let session = EncryptionPairQRSession(comparison: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        camera.failsToStart = true
        session.sceneChanged(to: .active)
        await session.requestCamera()
        session.start()
        #expect(!camera.running)
        camera.failsToStart = false
        session.retry()
        session.start()
        let interrupt = try #require(camera.interrupt)
        interrupt()
        #expect(!camera.running)
        session.retry()
        session.start()
        let frame = try #require(camera.frame)
        interrupt()
        #expect(camera.running)
        session.close(manual: true)
        frame(try scan(payload: partner.makeQR()))
        #expect(!camera.running)
        #expect(session.isClosed)
    }
}

extension EncryptionPairQRTests {
    func comparisons() throws -> (PartnerComparison, PartnerComparison) {
        let alice = try PersonalArchive.fresh(userID: UUID()).account
        let bob = try PersonalArchive.fresh(userID: UUID()).account
        let couple = UUID()
        return try (
            PartnerComparison(VerifiedPair(coupleID: couple, own: alice, peer: bob, epochs: [])),
            PartnerComparison(VerifiedPair(coupleID: couple, own: bob, peer: alice, epochs: []))
        )
    }

    func scan(payload: String) throws -> EncryptionPairQR.Symbol {
        let image = try #require(EncryptionPairQR(payload: payload)?.image())
        return try decode(image)
    }

    func scan(_ code: String) throws -> EncryptionPairQR.Symbol {
        let image = try #require(EncryptionPairQR(code: code)?.image())
        return try decode(image)
    }

    func unrelatedQR(_ text: String, correction: String = "M") throws -> EncryptionPairQR.Symbol {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(text.utf8)
        generator.correctionLevel = correction
        let symbol = try #require(generator.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let image = try #require(CIContext().createCGImage(
            symbol.composited(over: CIImage(color: .white)), from: symbol.extent.insetBy(dx: -40, dy: -40)
        ))
        return try decode(image)
    }

    func decode(_ image: CGImage) throws -> EncryptionPairQR.Symbol {
        #if targetEnvironment(simulator)
        // Vision cannot create its inference context on the simulator. Core Image still
        // reads the symbol from pixels and supplies the same corrected QR codewords.
        let detector = try #require(CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: CIContext(options: [.useSoftwareRenderer: true]),
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))
        let features = detector.features(in: CIImage(cgImage: image))
        let symbol = try #require(features.first as? CIQRCodeFeature)
        return EncryptionPairQR.Symbol(message: symbol.messageString, descriptor: symbol.symbolDescriptor)
        #else
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return try EncryptionPairQR.Symbol(#require(request.results?.first))
        #endif
    }

    @MainActor
    final class Camera: EncryptionPairQRCamera {
        var isSupported = true
        var failsToStart = false
        var permission = { true }
        private(set) var authorizations = 0
        private(set) var frame: ((EncryptionPairQR.Symbol?) -> Void)?
        private(set) var interrupt: (() -> Void)?
        var running: Bool { frame != nil }

        func authorize() -> Bool {
            authorizations += 1
            return permission()
        }

        func start(read: @escaping (EncryptionPairQR.Symbol?) -> Void, unavailable: @escaping () -> Void) throws {
            if failsToStart { throw CocoaError(.featureUnsupported) }
            frame = read
            interrupt = unavailable
        }

        func stop() {
            frame = nil
            interrupt = nil
        }
    }
}
