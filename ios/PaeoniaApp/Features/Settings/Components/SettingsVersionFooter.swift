import SwiftUI
import UIKit

/// The version and build on one line and the commit on the next, at the bottom of the You tab.
/// A tap copies all three for a support message.
struct SettingsVersionFooter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyCount = 0
    @State private var showsCopied = false

    private let info = Bundle.main.infoDictionary
    private var version: String { info?["CFBundleShortVersionString"] as? String ?? "" }
    private var build: String { info?["CFBundleVersion"] as? String ?? "" }
    private var commit: String { info?["PaeoniaGitCommit"] as? String ?? "" }

    private var versionLine: LocalizedStringResource { .settingsVersionNumber(version, build) }

    var body: some View {
        Button(action: copy) {
            ZStack {
                VStack(spacing: 0) {
                    Text(versionLine)
                    if !commit.isEmpty {
                        Text(verbatim: commit)
                    }
                }
                .opacity(showsCopied ? 0 : 1)
                Label(.settingsVersionCopied, systemImage: "checkmark")
                    .opacity(showsCopied ? 1 : 0)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .monospacedDigit()
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsCopied)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.settingsVersionCopy))
        .accessibilityValue(Text(verbatim: "\(String(localized: versionLine)) \(commit)"))
        .accessibilityIdentifier("settings.version.copy")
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
