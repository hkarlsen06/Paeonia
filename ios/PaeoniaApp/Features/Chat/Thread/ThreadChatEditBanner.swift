import SwiftUI

/// Sits above the composer while the person changes a message they sent, like
/// Tidex's edit banner. The cross, or Escape on a keyboard, stops editing.
struct ThreadChatEditBanner: View {
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: "pencil")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)
            Text(.dailyChatComposerEditing)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .padding(.trailing, PaeoniaSpacing.space32)
        .frame(minHeight: 44)
        .paeoniaGlassEffect(.regular, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous))
        .overlay(alignment: .trailing) {
            ThreadChatBannerCloseButton(label: .dailyChatComposerCancelEdit, action: onCancel)
        }
    }
}

struct ThreadChatBannerCloseButton: View {
    let label: LocalizedStringResource
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: 28, height: 28)
                .background(Color.paeoniaTextPrimary.paeoniaShade(.faint), in: Circle())
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(Text(label))
    }
}

struct ThreadChatComposerNotices: View {
    let hasPendingDelete: Bool
    @Binding var expiredCorrection: String?
    let notice: LocalizedStringResource?
    let needsMicrophoneAccess: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        if hasPendingDelete {
            Label(.dailyChatDeletedPending, systemImage: "clock")
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        if let expiredCorrection {
            HStack(spacing: PaeoniaSpacing.space8) {
                Button {
                    UIPasteboard.general.string = expiredCorrection
                    self.expiredCorrection = nil
                    PaeoniaHaptics.selection()
                } label: {
                    Label(.dailyChatEditCopyCorrection, systemImage: "doc.on.doc")
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("chat.edit.copyCorrection")
                Spacer()
                ThreadChatBannerCloseButton(label: .commonClose) { self.expiredCorrection = nil }
            }
        }
        if let notice {
            Text(notice)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PaeoniaSpacing.space8)
                .transition(.opacity)
        }
        if needsMicrophoneAccess {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text(.commonOpenSettings)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
    }
}
