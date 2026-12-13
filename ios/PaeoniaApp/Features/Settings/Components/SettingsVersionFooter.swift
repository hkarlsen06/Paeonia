import SwiftUI
import UIKit

/// The version, build and commit on three lines at the bottom of the You tab, with a button
/// that copies all three for a support message.
struct SettingsVersionFooter: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyCount = 0
    @State private var showsCopied = false

    private let info = Bundle.main.infoDictionary
    private var version: String { info?["CFBundleShortVersionString"] as? String ?? "" }
    private var build: String { info?["CFBundleVersion"] as? String ?? "" }
    private var commit: String { info?["PaeoniaGitCommit"] as? String ?? "" }

    var body: some View {
        // At accessibility sizes the lines take the full width and the button goes below them.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        layout {
            VStack(spacing: 0) {
                Text(.settingsVersionNumber(version))
                Text(.settingsVersionBuild(build))
                if !commit.isEmpty {
                    Text(verbatim: commit)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .monospacedDigit()
            .accessibilityElement(children: .combine)

            Button(action: copy) {
                Image(systemName: showsCopied ? "checkmark" : "doc.on.doc")
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.paeoniaPressableIcon)
            .accessibilityLabel(Text(.settingsVersionCopy))
            .accessibilityIdentifier("settings.version.copy")
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextTertiary)
        .task(id: copyCount) {
            guard showsCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            showsCopied = false
        }
    }

    private func copy() {
        UIPasteboard.general.string = ["Paeonia \(version) (\(build))", commit]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        copyCount += 1
        showsCopied = true
        PaeoniaHaptics.confirmed()
        AccessibilityNotification.Announcement(String(localized: .settingsVersionCopied)).post()
    }
}
