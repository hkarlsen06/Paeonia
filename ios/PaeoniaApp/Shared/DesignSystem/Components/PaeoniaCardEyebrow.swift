import SwiftUI

extension View {
    func paeoniaEyebrowStyle(foreground: Color = .paeoniaTextTertiary) -> some View {
        font(PaeoniaTypography.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(foreground)
    }
}
