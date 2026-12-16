import SwiftUI

private typealias PairQRSession = EncryptionPairQRSession<EncryptionPairCamera>

extension EnvironmentValues {
    @Entry var encryptionCameraEnabled = true
    #if DEBUG
    @Entry var encryptionSampleScan: String?
    #endif
}

struct EncryptionPartnerScanner<Label: View>: View {
    let comparison: PartnerComparison
    let onScan: (String) -> Void
    let onCompare: () -> Void
    @ViewBuilder let label: Label

    @State private var session: PairQRSession?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.encryptionCameraEnabled) private var cameraEnabled
    #if DEBUG
    @Environment(\.encryptionSampleScan) private var sampleScan
    #endif

    var body: some View {
        Button(action: scan) { label }
            .accessibilityIdentifier("encryption.pairQR.scan")
            .task(id: session?.id) {
                guard let session else { return }
                session.sceneChanged(to: cameraScene)
                await session.requestCamera()
            }
            .onChange(of: cameraScene) { _, phase in session?.sceneChanged(to: phase) }
            .onChange(of: comparison) { session?.close() }
            .onChange(of: session?.isClosed) { _, closed in
                if closed == true { session = nil }
            }
            .sheet(item: session?.shouldPresent == true ? $session : .constant(nil)) { session in
                EncryptionPairQRSheet(session: session, onCompare: onCompare)
                    .presentationBackground(.paeoniaBackgroundPrimary)
            }
    }

    private var cameraScene: ScenePhase {
        AppLockModel.shared.isLocked ? .background : scenePhase
    }

    private func scan() {
        guard session == nil else { return }
        let camera = EncryptionPairCamera(enabled: cameraEnabled)
        #if DEBUG
        camera.samplePayload = sampleScan
        #endif
        session = PairQRSession(comparison: comparison, camera: camera, onScan: onScan)
    }
}

private struct EncryptionPairQRSheet: View {
    let session: PairQRSession
    let onCompare: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityFocusState private var readsProblem: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var scrollsProgress: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }

    @ViewBuilder private var pinnedProgress: some View {
        if !scrollsProgress {
            EncryptionProgress(.compare, .last)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.top, PaeoniaSpacing.space16)
                .accessibilitySortPriority(1)
        }
    }

    var body: some View {
        NavigationStack {
            PaeoniaScreenScroll {
                VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                    if scrollsProgress {
                        EncryptionProgress(.compare, .last)
                            .multilineTextAlignment(.leading)
                    }
                    scanner
                    Button { session.close(manual: true) } label: {
                        Text(.encryptionCompareCall)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .accessibilityIdentifier("encryption.pairQR.manual")
                }
                .multilineTextAlignment(.center)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .contentMargins(for: .container, edges: .horizontal)
            }
            .safeAreaBar(edge: .top, spacing: 0) { pinnedProgress }
            .paeoniaScreenBackground()
            .navigationTitle(Text(.encryptionPairQRScan))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { session.close() }
                        .accessibilityIdentifier("encryption.pairQR.close")
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in session.sceneChanged(to: phase) }
        .onDisappear {
            session.close()
            if case .manual = session.phase, scenePhase == .active, !AppLockModel.shared.isLocked {
                onCompare()
            }
        }
    }

    @ViewBuilder
    private var scanner: some View {
        if case let .problem(problem) = session.phase {
            guidance(problem.message)
                .accessibilityFocused($readsProblem)
                .onAppear { readsProblem = true }
                .accessibilityIdentifier("encryption.pairQR.problem")
            if session.canRetry {
                Button(action: session.retry) {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("encryption.pairQR.retry")
            }
        } else if session.isPreparing {
            ProgressView()
                .accessibilityLabel(Text(.commonLoading))
                .task { session.start() }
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
        case .denied: .encryptionCompareCameraDenied
        case .unavailable: .encryptionCompareCameraUnavailable
        case .invalid: .encryptionCompareQrInvalid
        case .ownCode: .encryptionPairQROwnCode
        }
    }
}
