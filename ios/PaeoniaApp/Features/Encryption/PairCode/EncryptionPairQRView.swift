import SwiftUI

private typealias PairQRSession = EncryptionPairQRSession<EncryptionPairCamera>

extension EnvironmentValues {
    @Entry var encryptionCameraEnabled = true
    #if DEBUG
    @Entry var encryptionSampleScan: String?
    #endif
}

/// One QR action as a compact chip beside the code it belongs to: show this
/// phone's code, or scan the partner's into the field. Each chip owns its sheet.
struct EncryptionPairQRView: View {
    enum Action {
        case show
        case scan((String) -> Void)
    }

    let code: String
    let action: Action

    @State private var session: PairQRSession?
    @Environment(\.encryptionCameraEnabled) private var cameraEnabled
    #if DEBUG
    @Environment(\.encryptionSampleScan) private var sampleScan
    #endif

    var body: some View {
        if let own = EncryptionPairQR(code: code) {
            button(own)
                .sheet(item: $session) { session in
                    EncryptionPairQRSheet(session: session)
                        .presentationBackground(.paeoniaBackgroundPrimary)
                }
                .onChange(of: code) { session?.close() }
        }
    }

    @ViewBuilder
    private func button(_ own: EncryptionPairQR) -> some View {
        switch action {
        case .show:
            Button {
                session = PairQRSession(own: own, camera: EncryptionPairCamera(enabled: false), onScan: nil)
            } label: {
                chip(.encryptionPairQRShow, symbol: "qrcode")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("encryption.pairQR.show")
        case let .scan(onScan):
            Button {
                #if DEBUG
                if !cameraEnabled, let sampleScan {
                    onScan(EncryptionCode.normalized(sampleScan))
                    return
                }
                #endif
                session = PairQRSession(own: own, camera: EncryptionPairCamera(enabled: cameraEnabled), onScan: onScan)
            } label: {
                chip(.encryptionPairQRScan, symbol: "qrcode.viewfinder")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("encryption.pairQR.scan")
        }
    }

    private func chip(_ title: LocalizedStringResource, symbol: String) -> some View {
        Label {
            Text(title)
                .foregroundStyle(.paeoniaTextPrimary)
        } icon: {
            Image(systemName: symbol)
        }
        .labelStyle(.titleAndIcon)
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.paeoniaAccentPrimary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .background(Color.paeoniaAccentWell, in: .capsule)
        .paeoniaTapTarget()
    }
}

private struct EncryptionPairQRSheet: View {
    let session: PairQRSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var readsProblem: Bool

    var body: some View {
        NavigationStack {
            PaeoniaScreenScroll {
                VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                    content
                }
                .multilineTextAlignment(.center)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .contentMargins(for: .container, edges: .horizontal)
            }
            .paeoniaScreenBackground()
            .navigationTitle(Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { session.close() }
                        .accessibilityIdentifier("encryption.pairQR.close")
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in session.sceneChanged(to: phase) }
        .onChange(of: session.isClosed, initial: true) { _, closed in
            if closed { dismiss() }
        }
        .onDisappear {
            if case .scanned = session.phase, scenePhase == .active {
                AccessibilityNotification.Announcement(String(localized: .encryptionPairQRScanned)).post()
            }
            session.close()
        }
    }

    private var title: LocalizedStringResource {
        session.showsOwnCode ? .encryptionPairQRYourCode : .encryptionPairQRScan
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .waiting where session.showsOwnCode:
            if session.isPreparing { loading }
        case let .showing(image):
            if let image, scenePhase == .active {
                Image(image, scale: 1, label: Text(.encryptionPairQRYourCode))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
                    .accessibilityIgnoresInvertColors()
                    .privacySensitive()
                    .accessibilityIdentifier("encryption.pairQR.image")
                guidance(.encryptionPairQRShowGuide)
            } else if image == nil {
                guidance(.encryptionPairQRDisplayFailed)
            }
        case .scanned, .closed:
            EmptyView()
        default:
            scanner
            Button { session.close() } label: {
                Text(.encryptionPairQRManual)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("encryption.pairQR.manual")
        }
    }

    @ViewBuilder
    private var scanner: some View {
        if case let .problem(problem) = session.phase {
            guidance(problem.message)
                .accessibilityFocused($readsProblem)
                .onAppear { readsProblem = true }
                .accessibilityIdentifier("encryption.pairQR.problem")
            if problem != .denied {
                Button(action: session.retry) {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("encryption.pairQR.retry")
            }
        } else if session.isPreparing {
            loading
        } else if let controller = session.camera.controller, scenePhase == .active {
            EncryptionPairCameraPreview(controller: controller)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
                .allowsHitTesting(false)
                .accessibilityIgnoresInvertColors()
                .accessibilityHidden(true)
                .privacySensitive()
            guidance(.encryptionPairQRScanGuide)
        }
    }

    private var loading: some View {
        ProgressView()
            .accessibilityLabel(Text(.commonLoading))
            .task { await session.prepare() }
    }

    private func guidance(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private extension EncryptionPairQRSession.Problem {
    var message: LocalizedStringResource {
        switch self {
        case .denied: .encryptionPairQRDenied
        case .unavailable: .encryptionPairQRUnavailable
        case .invalid: .encryptionPairQRInvalid
        case .ownCode: .encryptionPairQROwnCode
        }
    }
}
