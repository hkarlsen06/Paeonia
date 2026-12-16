import SwiftUI

/// One line under the envelope that tells the story so far. It keeps the height of
/// its longest line, so nothing around it moves as the story goes on.
struct EncryptionIllustrationStatus: View {
    enum Status: String, CaseIterable {
        case letter, waiting, rejected, opened, failed
    }

    let status: Status

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(Status.allCases, id: \.self) { line in
                Text(text(line))
                    .hidden()
                    .accessibilityHidden(true)
            }
            Text(text(status))
                .foregroundStyle(status == .failed ? Color.paeoniaWarning : .paeoniaTextPrimary)
                .accessibilityIdentifier("encryption.illustration." + status.rawValue)
                .id(status)
                .transition(.paeoniaPhase(reduceMotion: reduceMotion))
        }
        .font(PaeoniaTypography.body)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: status)
    }

    private func text(_ status: Status) -> LocalizedStringResource {
        switch status {
        case .letter: .encryptionIllustrationLetter
        case .waiting: .encryptionIllustrationWaiting
        case .rejected: .encryptionIllustrationRejected
        case .opened: .encryptionIllustrationOpened
        case .failed: .encryptionIllustrationFailed
        }
    }
}
