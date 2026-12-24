import SwiftUI

/// The way down to what stands under the first screen: the renewal terms, Restore purchases,
/// the terms and the privacy policy. It sits on the tray's top edge and leaves once the person
/// has scrolled there.
struct PaywallMoreButton: View {
    static let face = PaeoniaSpacing.space32

    let isShown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.footnote.weight(.bold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: Self.face))
        .opacity(isShown ? 1 : 0)
        .animation(PaeoniaMotion.stateChange, value: isShown)
        .disabled(!isShown)
        .accessibilityHidden(!isShown)
        .accessibilityLabel(Text(.paywallMore))
        .accessibilityIdentifier("paywall.more")
    }
}
