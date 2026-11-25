import SwiftUI
import UIKit

/// The invite entry of a screen that also lets a partner paste the link they copied.
/// While the clipboard holds something that looks like a link, it shows a "Got an
/// invite?" prompt with the system Paste button. Otherwise it shows `fallback`,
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
    /// Draws the prompt as a secondary button that opens the code sheet, with the Paste
    /// button inside its trailing end. Otherwise the prompt is plain text beside it.
    var isButton = false
    let pasteIdentifier: String
    /// A Paeonia join link was pasted, with its code.
    let onJoinLink: (String) -> Void
    /// Something else was pasted, or the prompt button was tapped. The screen opens its
    /// code sheet, so the partner can still type the code.
    let openCodeSheet: () -> Void
    @ViewBuilder let fallback: Fallback

    @Environment(\.scenePhase) private var scenePhase
    @State private var clipboardHasLink = false
    @State private var pasteSize = CGSize.zero
    @State private var rowHeight: CGFloat = 0

    var body: some View {
        Group {
            if !clipboardHasLink {
                fallback
            } else if isButton {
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
            clipboardHasLink = patterns?.contains(\.probableWebURL) ?? false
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
        .frame(maxWidth: .infinity, minHeight: minHeight)
    }

    /// The Paste button sits the same gap in from the row's top, bottom and trailing edge,
    /// so its capsule is concentric with the row's. The prompt keeps clear of it.
    private var buttonRow: some View {
        let pasteInset = max(0, (rowHeight - pasteSize.height) / 2)
        return Button(action: openCodeSheet) {
            Text(.welcomeInvitePastePrompt)
                .padding(.trailing, pasteSize.width + pasteInset)
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeight = $0 }
        .overlay(alignment: .trailing) {
            pasteButton
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pasteSize = $0 }
                .padding(.trailing, pasteInset)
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
                openCodeSheet()
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
        .tint(.paeoniaAccentSecondary)
        .accessibilityIdentifier(pasteIdentifier)
    }
}
