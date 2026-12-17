import SwiftUI

/// When the other phone missed the first scan, it can still check the signed
/// proposal directly. Keep both the QR and the read-aloud code hidden at rest.
struct PartnerReferenceCode: View {
    let comparison: PartnerComparison
    @Binding var payload: String?
    var coordinate = true
    @State private var guide = PartnerCheckGuide()
    @State private var reading: Bool?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured

    private var expanded: Bool { payload != nil }
    private var channel: PartnerCheckChannel { comparison.guideChannel(settings: false) }
    private var canFollow: Bool {
        coordinate && scenePhase == .active && !isSceneCaptured && !AppLockModel.shared.isLocked
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 0) {
                EncryptionRowLabel(
                    expanded ? .encryptionVerifyHideMine : .encryptionVerifyShowMine, symbol: "qrcode"
                )
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .padding(.trailing, PaeoniaSpacing.space16)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityValue(Text(expanded ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed))
        .accessibilityIdentifier("encryption.awaiting.show")
        .disabled(isSceneCaptured)
        .task(id: canFollow ? channel : nil) {
            if canFollow { await guide.watch(channel) }
        }
        .onChange(of: guide.suggestion) { _, suggestion in
            guard canFollow, let suggestion, suggestion.channel == channel else { return }
            reading = switch suggestion.method {
            case .read: true
            case .listen: false
            case .show, .scan: nil
            }
            guard reading != nil || suggestion.method == .show else { return }
            if !expanded { payload = comparison.makeQR() }
        }
        .onChange(of: isSceneCaptured) { _, captured in
            if captured { hide() }
        }
        .onChange(of: scenePhase) { _, phase in
            // Reading aloud goes on during a call in the Phone app.
            if phase == .background, reading == nil { hide() }
        }
        .onChange(of: comparison) { hide() }
        .onDisappear { hide() }
        .onChange(of: AppLockModel.shared.isLocked) { _, locked in
            if locked { hide() }
        }
        if let payload {
            if let reading {
                Text(reading ? .encryptionCompareReadMessage : .encryptionCompareListenMessage)
                    .padding(.horizontal, PaeoniaSpacing.space16)
            } else {
                PartnerQRDisplay(payload: payload)
                    .padding(.horizontal, PaeoniaSpacing.space16)
            }
            PartnerSafetyCode(code: comparison.safetyCode)
                .task {
                    do { try await Task.sleep(for: .seconds(PartnerScan.lifetime)) } catch { return }
                    guard !Task.isCancelled else { return }
                    hide()
                }
        }
    }

    private func toggle() {
        if expanded {
            hide()
        } else {
            payload = comparison.makeQR()
            if canFollow { guide.choose(.show, on: channel) }
        }
    }

    private func hide() {
        guide.dismiss()
        reading = nil
        payload = nil
    }
}

struct PartnerQRDisplay: View {
    let payload: String
    var body: some View {
        PairingQRImage(qr: EncryptionPairQR(payload: payload), label: .encryptionPairQRYourCode,
                       failure: .encryptionPairQRDisplayFailed, identifier: "encryption.pairQR.image")
    }
}

struct InvitationQRDisplay: View {
    let value: String
    let label: LocalizedStringResource
    let failure: LocalizedStringResource

    var body: some View {
        PairingQRImage(qr: EncryptionPairQR(invitation: value), label: label,
                       failure: failure, identifier: "pairing.invite.qr.image")
    }
}

private struct PairingQRImage: View {
    let qr: EncryptionPairQR?
    let label: LocalizedStringResource
    let failure: LocalizedStringResource
    let identifier: String
    @State private var image: CGImage?
    @State private var failed = false
    @State private var renderedQR: EncryptionPairQR?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured

    var body: some View {
        // The square is reserved before the image is drawn, so the code below it
        // does not move down when the image arrives.
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 264)
            .overlay { content }
            .frame(maxWidth: .infinity)
            .privacySensitive()
            .task(id: qr) {
                let rendered = await Self.render(qr)
                guard !Task.isCancelled else { return }
                image = rendered
                renderedQR = qr
                failed = rendered == nil
            }
    }

    private var content: some View {
        Group {
            if let image, renderedQR == qr, scenePhase == .active, !isSceneCaptured, !AppLockModel.shared.isLocked {
                Image(image, scale: 1, label: Text(label))
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
                    .accessibilityIgnoresInvertColors()
                    .accessibilityIdentifier(identifier)
            } else if failed {
                Text(failure)
                    .foregroundStyle(.paeoniaTextSecondary)
            } else {
                ProgressView().accessibilityLabel(Text(.commonLoading))
            }
        }
    }

    @concurrent
    private static func render(_ qr: EncryptionPairQR?) async -> CGImage? {
        qr?.image()
    }
}

/// Keep groups intact on narrow screens without shrinking the person's text size.
struct PartnerSafetyCode: View {
    let code: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            rows(4)
            rows(2)
            rows(1)
        }
        .font(PaeoniaTypography.bodyEmphasis.monospaced())
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.vertical, PaeoniaSpacing.space20)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity)
        .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20))
        .privacySensitive()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.encryptionCompareCode))
        .accessibilityValue(Text(verbatim: code).speechSpellsOutCharacters())
        .accessibilityIdentifier("encryption.code.shown")
    }

    private func rows(_ width: Int) -> some View {
        let groups = code.split(separator: " ")
        let lines = stride(from: 0, to: groups.count, by: width).map {
            groups[$0...].prefix(width).joined(separator: "  ")
        }
        return Text(verbatim: lines.joined(separator: "\n"))
            .lineSpacing(PaeoniaSpacing.space8)
            .fixedSize()
    }
}
