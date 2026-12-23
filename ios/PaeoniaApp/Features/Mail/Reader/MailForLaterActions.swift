import SwiftUI

/// What the person can do with a letter kept for a moment. Leaving it closed is as easy as
/// opening it, and they read that the author will know before they choose.
struct MailForLaterActions: View {
    let partnerName: String
    let onOpen: () -> Void
    let onKeep: () -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Text(.mailReaderShowsOpened(partnerName))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onOpen) {
                Text(.mailReaderOpenNow)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("mail.reader.openNow")
            Button(action: onKeep) {
                Text(.mailReaderKeepForLater)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("mail.reader.keepForLater")
        }
    }
}
