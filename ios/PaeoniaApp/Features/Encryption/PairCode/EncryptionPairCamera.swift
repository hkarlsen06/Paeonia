import AVFoundation
import SwiftUI
import Vision
import VisionKit

@MainActor
final class EncryptionPairCamera: EncryptionPairQRCamera, DataScannerViewControllerDelegate {
    private(set) var controller: DataScannerViewController?
    private var read: ((EncryptionPairQR.Symbol?) -> Void)?
    private var unavailable: (() -> Void)?
    private let enabled: Bool
    #if DEBUG
    var samplePayload: String?
    #endif

    init(enabled: Bool) {
        self.enabled = enabled
    }

    var isSupported: Bool {
        #if DEBUG
        if !enabled, samplePayload != nil { return true }
        #endif
        return enabled && DataScannerViewController.isSupported
            && AVCaptureDevice.authorizationStatus(for: .video) != .restricted
            && AVCaptureDevice.default(for: .video) != nil
    }

    func authorize() async -> Bool {
        #if DEBUG
        if !enabled, samplePayload != nil { return true }
        #endif
        guard enabled else { return false }
        return switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    func start(read: @escaping (EncryptionPairQR.Symbol?) -> Void, unavailable: @escaping () -> Void) throws {
        #if DEBUG
        if !enabled, let samplePayload {
            read((EncryptionPairQR(payload: samplePayload) ?? EncryptionPairQR(invitation: samplePayload))?.sample)
            return
        }
        #endif
        guard enabled, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              DataScannerViewController.isAvailable else {
            unavailable()
            return
        }
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        self.read = read
        self.unavailable = unavailable
        controller = scanner
        scanner.delegate = self
        try scanner.startScanning()
    }

    func stop() {
        controller?.delegate = nil
        controller?.stopScanning()
        controller = nil
        read = nil
        unavailable = nil
    }

    func dataScanner(
        _ scanner: DataScannerViewController, didAdd _: [RecognizedItem], allItems: [RecognizedItem]
    ) {
        guard scanner === controller else { return }
        guard allItems.count == 1, case let .barcode(item) = allItems.first else {
            read?(nil)
            return
        }
        read?(EncryptionPairQR.Symbol(item.observation))
    }

    func dataScanner(
        _ scanner: DataScannerViewController,
        becameUnavailableWithError _: DataScannerViewController.ScanningUnavailable
    ) {
        guard scanner === controller else { return }
        unavailable?()
    }
}

struct EncryptionPairCameraPreview: UIViewControllerRepresentable {
    let controller: DataScannerViewController

    func makeUIViewController(context: Context) -> DataScannerViewController { controller }

    func updateUIViewController(_: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: ()) {
        controller.delegate = nil
        controller.stopScanning()
    }
}
