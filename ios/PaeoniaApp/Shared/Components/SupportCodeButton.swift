import SwiftUI
import UIKit

extension EnvironmentValues {
    /// The signed-in person's account ID, which `SupportCodeButton` copies.
    @Entry var supportUserID: UUID?
}

/// Copies the person's account ID. Names are encrypted, so this is how support finds the account of
/// someone who writes from outside the app. Admin search takes it as it is, and it signs nobody in.
/// Shows nothing while no account is known. Keep it off screens with an approval code, which nobody
/// may send to support.
struct SupportCodeButton: View {
    /// A menu row in the You tab. Elsewhere the title and icon sit together.
    var isMenuRow = false

    @Environment(\.supportUserID) private var userID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyCount = 0
    @State private var showsCopied = false

    var body: some View {
        if let userID {
            Button {
                copy(userID)
            } label: {
                if isMenuRow {
                    LabeledContent {
                        icon
                            .font(PaeoniaTypography.caption)
                            .foregroundStyle(.paeoniaTextTertiary)
                    } label: {
                        SettingsMenuLabel(.supportCodeCopy, systemImage: "person.text.rectangle.fill")
                    }
                } else {
                    HStack(spacing: PaeoniaSpacing.space4) {
                        Text(.supportCodeCopy)
                            .multilineTextAlignment(.center)
                        icon.imageScale(.small)
                    }
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
                }
            }
            .accessibilityIdentifier("support.code.copy")
            .task(id: copyCount) {
                guard showsCopied else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                showsCopied = false
            }
        }
    }

    private var icon: some View {
        Image(systemName: showsCopied ? "checkmark" : "doc.on.doc")
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    private func copy(_ userID: UUID) {
        UIPasteboard.general.string = userID.uuidString.lowercased()
        copyCount += 1
        showsCopied = true
        PaeoniaHaptics.confirmed()
        AccessibilityNotification.Announcement(String(localized: .supportCodeCopied)).post()
    }
}
