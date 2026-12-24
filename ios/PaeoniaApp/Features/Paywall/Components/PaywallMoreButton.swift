import SwiftUI

/// The way down to what stands under the first screen: the renewal terms, Restore purchases,
/// the terms and the privacy policy. It leaves once the person has scrolled there.
struct PaywallMoreButton: View {
    static let height = PaeoniaSpacing.space32

    let isShown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.buttonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .frame(height: Self.height)
        .opacity(isShown ? 1 : 0)
        .animation(PaeoniaMotion.stateChange, value: isShown)
        .disabled(!isShown)
        .accessibilityHidden(!isShown)
        .accessibilityLabel(Text(.paywallMore))
        .accessibilityIdentifier("paywall.more")
    }
}
