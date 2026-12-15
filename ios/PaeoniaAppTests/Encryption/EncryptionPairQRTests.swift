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

    @MainActor
    @Test func displayAndUnsupportedDevicesNeverAskForAccess() async throws {
        let own = try #require(EncryptionPairQR(code: ownCode))
        let camera = Camera()
        let display = EncryptionPairQRSession(own: own, camera: camera, onScan: nil)
        display.sceneChanged(to: .active)
        await display.prepare()
        guard case let .showing(image?) = display.phase else {
            Issue.record("Expected a QR image without camera access.")
            return
        }
        #expect(own.read(try decode(image)) == .ownCode)
        display.sceneChanged(to: .background)
        #expect(display.isClosed)
        camera.isSupported = false
        let scanner = EncryptionPairQRSession(own: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        scanner.sceneChanged(to: .active)
        await scanner.prepare()
        guard case .problem(.unavailable) = scanner.phase else {
            Issue.record("Expected manual entry when scanning is unavailable.")
            return
        }
        #expect(camera.authorizations == 0)
        #expect(!camera.running)
    }

    @MainActor
    @Test func denialOrDismissalWhileAskingKeepsTheCameraOff() async throws {
        let own = try #require(EncryptionPairQR(code: ownCode))
        let camera = Camera()
        camera.permission = { false }
        let session = EncryptionPairQRSession(own: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        session.sceneChanged(to: .active)
        await session.prepare()
        guard case .problem(.denied) = session.phase else {
            Issue.record("Expected manual entry after denial.")
            return
        }
        #expect(!camera.running)
        session.retry()
        camera.permission = { [weak session] in
            session?.close()
            return true
        }
        await session.prepare()
        #expect(session.isClosed)
        #expect(!camera.running)
    }

    @MainActor
    @Test func aScanWaitsForAnActiveSceneAndStopsBeforeReturningOneCode() async throws {
        let own = try #require(EncryptionPairQR(code: ownCode))
        let camera = Camera()
        var entered: [String] = []
        let session = EncryptionPairQRSession(own: own, camera: camera) { code in
            #expect(!camera.running)
            entered.append(code)
        }
        camera.permission = { [weak session] in
            session?.sceneChanged(to: .inactive)
            return true
        }
        session.sceneChanged(to: .active)
        await session.prepare()
        #expect(!camera.running)
        session.sceneChanged(to: .active)
        #expect(camera.running)
        let frame = try #require(camera.frame)
        let other = try scan(otherCode)
        frame(other)
        frame(other)
        #expect(entered == [otherCode])
        #expect(session.isClosed)
    }

    @MainActor
    @Test func ambiguousOwnAndInterruptedScansDiscardLateFrames() async throws {
        let own = try #require(EncryptionPairQR(code: ownCode))
        let camera = Camera()
        let session = EncryptionPairQRSession(own: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        session.sceneChanged(to: .active)
        await session.prepare()
        let ambiguous = try #require(camera.frame)
        ambiguous(nil)
        #expect(!camera.running)
        ambiguous(try scan(otherCode))
        session.retry()
        await session.prepare()
        let ownFrame = try #require(camera.frame)
        ambiguous(try scan(otherCode))
        #expect(camera.running)
        ownFrame(try scan(ownCode))
        #expect(!camera.running)
        session.retry()
        await session.prepare()
        let interrupted = try #require(camera.frame)
        session.sceneChanged(to: .inactive)
        session.sceneChanged(to: .active)
        interrupted(try scan(otherCode))
        #expect(!camera.running)
        #expect(session.isClosed)
    }

    @MainActor
    @Test func scannerFailuresAllowManualEntryAndCannotInterruptANewAttempt() async throws {
        let own = try #require(EncryptionPairQR(code: ownCode))
        let camera = Camera()
        let session = EncryptionPairQRSession(own: own, camera: camera) { _ in Issue.record("Unexpected scan.") }
        camera.failsToStart = true
        session.sceneChanged(to: .active)
        await session.prepare()
        #expect(!camera.running)
        camera.failsToStart = false
        session.retry()
        await session.prepare()
        let interrupt = try #require(camera.interrupt)
        interrupt()
        #expect(!camera.running)
        session.retry()
        await session.prepare()
        let frame = try #require(camera.frame)
        interrupt()
        #expect(camera.running)
        session.close()
        frame(try scan(otherCode))
        #expect(!camera.running)
        #expect(session.isClosed)
    }

    private func scan(_ code: String) throws -> EncryptionPairQR.Symbol {
        let image = try #require(EncryptionPairQR(code: code)?.image())
        return try decode(image)
    }

    private func unrelatedQR(_ text: String) throws -> EncryptionPairQR.Symbol {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(text.utf8)
        let symbol = try #require(generator.outputImage).transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let image = try #require(CIContext().createCGImage(
            symbol.composited(over: CIImage(color: .white)), from: symbol.extent.insetBy(dx: -40, dy: -40)
        ))
        return try decode(image)
    }

    private func decode(_ image: CGImage) throws -> EncryptionPairQR.Symbol {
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
    private final class Camera: EncryptionPairQRCamera {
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
