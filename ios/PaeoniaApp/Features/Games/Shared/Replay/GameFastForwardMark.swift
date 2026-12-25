import SwiftUI

/// The mark in the corner of a drawing while its replay runs fast.
struct GameFastForwardMark: View {
    var body: some View {
        Image(systemName: "forward.fill")
            .font(.title3)
            .foregroundStyle(.paeoniaTextSecondary)
            .padding(PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .accessibilityHidden(true)
    }
}
