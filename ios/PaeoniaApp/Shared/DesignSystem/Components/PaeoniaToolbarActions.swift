import SwiftUI

/// A native confirmation item. The system supplies the glass and press interaction,
/// but its default white label has too little contrast on the pink fill.
package struct PaeoniaToolbarConfirmation: View {
    private let title: LocalizedStringResource
    private let isLoading: Bool
    private let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    package init(_ title: LocalizedStringResource, isLoading: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isLoading = isLoading
        self.action = action
    }

    package var body: some View {
        Button(role: .confirm, action: action) {
            Text(title)
                .foregroundStyle(isEnabled ? .paeoniaTextInverse : .paeoniaTextTertiary)
                // iOS swaps the pink fill for muted glass while the action is disabled.
                .modifier(PaeoniaButtonLoadingModifier(isLoading: isLoading, spinnerColor: .paeoniaTextPrimary))
        }
        .tint(.paeoniaAccentPrimary)
        .disabled(isLoading)
        .accessibilityLabel(Text(title))
        .accessibilityValue(isLoading ? Text(.commonLoading) : Text(verbatim: ""))
    }
}

/// The native close symbol over the same material as the toolbar's Cancel action.
package struct PaeoniaToolbarClose: View {
    package let action: () -> Void

    package init(action: @escaping () -> Void) {
        self.action = action
    }

    package var body: some View {
        Button(role: .close, action: action)
            .tint(.paeoniaTextPrimary)
    }
}
