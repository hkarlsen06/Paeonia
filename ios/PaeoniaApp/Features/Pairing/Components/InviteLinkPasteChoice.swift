import SwiftUI
import UIKit

/// The invite entry of a screen that also lets a partner paste the link they copied.
/// While the clipboard holds something that looks like a link, it shows a "Got an
/// invite?" prompt with the system Paste button. The manual entry action
/// stays available in both layouts.
///
/// The `/join` web page copies the invite link when a partner without the app taps
/// "Install", because the link itself is lost on the way through the App Store. Checking
/// the clipboard's pattern does not read it, so iOS shows no paste prompt. Only the
/// system paste button reads it. The check runs again on each return to the app, since
/// the link may be copied after the screen first appeared.
struct InviteLinkPasteChoice: View {
    enum Placement {
        case welcome
        case paywall
    }

    let placement: Placement
    /// A Paeonia join link or a complete invitation message was pasted.
    let onJoinLink: (PendingJoinInvite) -> Void
    /// Something else was pasted, or the prompt button was tapped. The screen opens its
    /// code sheet, so the partner can still type the code.
    let openCodeSheet: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var clipboardHasLink = false

    private var inviteIdentifier: String {
        placement == .welcome ? "welcome.invited" : "paywall.haveInviteCode"
    }

    var body: some View {
        Group {
            if !clipboardHasLink {
                fallback
            } else if placement == .welcome {
                buttonRow
            } else {
                plainRow
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                return
            }
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            guard !Task.isCancelled else { return }
            clipboardHasLink = patterns?.contains(\.probableWebURL) ?? false
        }
    }

    @ViewBuilder
    private var fallback: some View {
        switch placement {
        case .welcome:
            Button(action: openCodeSheet) { Text(.welcomeInvitedButton) }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier(inviteIdentifier)
        case .paywall:
            Button(action: openCodeSheet) {
                Text(.paywallInviteEntry)
                    .foregroundStyle(.paeoniaAccentPrimary)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier(inviteIdentifier)
        }
    }

    private var plainRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                prompt
                pasteButton
            }

            VStack(spacing: PaeoniaSpacing.space8) {
                prompt
                pasteButton
            }
        }
        .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
    }

    /// The prompt and Paste size independently. Neither side shrinks when the other wraps.
    private var buttonRow: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                prompt
                    .frame(maxWidth: .infinity)
                pasteButton
            }
            .padding(.horizontal, PaeoniaSpacing.space8)
            .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
            .background(.paeoniaSurfacePrimary, in: shape)
            .overlay {
                shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                    .allowsHitTesting(false)
            }

            VStack(spacing: PaeoniaSpacing.space12) {
                fallback
                pasteButton
            }
        }
    }

    private var prompt: some View {
        Button(action: openCodeSheet) {
            Text(.welcomeInvitePastePrompt)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(placement == .welcome ? .paeoniaTextPrimary : .paeoniaAccentPrimary)
                .multilineTextAlignment(.center)
                .frame(
                    maxWidth: placement == .welcome ? .infinity : nil,
                    minHeight: PaeoniaSpacing.compactButtonHeight
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityHint(Text(.pairingCodeEntryTitle))
        .accessibilityIdentifier(inviteIdentifier)
    }

    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            do {
                if let invite = try PendingJoinInvite.pasted(in: strings.joined(separator: " ")) {
                    onJoinLink(invite)
                    return
                }
            } catch {
                bannerCenter.show(.error(message: String(localized: .pairingJoinErrorPrivateInvite)), for: .pairingCode)
            }
            openCodeSheet()
        }
        .paeoniaPasteStyle()
        .accessibilityIdentifier(placement == .welcome ? "welcome.paste" : "paywall.paste")
    }
}
