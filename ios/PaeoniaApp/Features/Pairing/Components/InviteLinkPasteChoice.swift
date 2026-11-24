import SwiftUI
import UIKit

/// The invite entry of a screen that also lets a partner paste the link they copied.
/// While the clipboard holds something that looks like a link, it shows a "Got an
/// invite link?" prompt beside the system Paste button. Otherwise it shows `fallback`,
/// the screen's own button for typing a code. The welcome screen and the paywall use it.
///
/// The `/join` web page copies the invite link when a partner without the app taps
/// "Install", because the link itself is lost on the way through the App Store. Checking
/// the clipboard's pattern does not read it, so iOS shows no paste prompt. Only the
/// system paste button reads it. The check runs again on each return to the app, since
/// the link may be copied after the screen first appeared.
struct InviteLinkPasteChoice<Fallback: View>: View {
    /// Keeps a row at the height of the button it replaces.
    let minHeight: CGFloat
    let pasteIdentifier: String
    /// A Paeonia join link was pasted, with its code.
    let onJoinLink: (String) -> Void
    /// Anything else was pasted. The screen opens its code sheet, so the partner can
    /// still type the code.
    let onOtherText: () -> Void
    @ViewBuilder let fallback: Fallback

    @Environment(\.scenePhase) private var scenePhase
    @State private var clipboardHasLink = false

    var body: some View {
        Group {
            if clipboardHasLink {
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
                .frame(maxWidth: .infinity, minHeight: minHeight)
            } else {
                fallback
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                return
            }
            let patterns = try? await UIPasteboard.general.detectedPatterns(for: [\.probableWebURL])
            clipboardHasLink = patterns?.contains(\.probableWebURL) ?? false
        }
    }

    private var prompt: some View {
        Text(.welcomeInvitePastePrompt)
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
    }

    private var pasteButton: some View {
        PasteButton(payloadType: String.self) { strings in
            if let code = PairingInviteCode.joinLinkCode(in: strings.joined(separator: " ")) {
                onJoinLink(code)
            } else {
                onOtherText()
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(.paeoniaAccentSecondary)
        .accessibilityIdentifier(pasteIdentifier)
    }
}
