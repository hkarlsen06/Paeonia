import SwiftUI

/// One line under the envelope that says where the story is.
struct EncryptionIllustrationStatus: View {
    enum Status: String {
        case waiting, rejected, opened, failed
    }

    let status: Status?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let status {
                Label {
                    Text(text(status))
                } icon: {
                    Image(systemName: symbol(status))
                        .foregroundStyle(tint(status))
                }
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("encryption.illustration." + status.rawValue)
                .id(status)
                .transition(.paeoniaPhase(reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: status)
    }

    private func text(_ status: Status) -> LocalizedStringResource {
        switch status {
        case .waiting: .encryptionIllustrationWaiting
        case .rejected: .encryptionIllustrationRejected
        case .opened: .encryptionIllustrationOpened
        case .failed: .encryptionIllustrationFailed
        }
    }

    private func symbol(_ status: Status) -> String {
        switch status {
        case .waiting: "lock.fill"
        case .rejected: "key.slash"
        case .opened: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        }
    }

    private func tint(_ status: Status) -> Color {
        switch status {
        case .opened: .paeoniaSuccess
        case .failed: .paeoniaWarning
        default: .paeoniaOrnament
        }
    }
}
