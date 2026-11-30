import SwiftUI

/// "Play something else" under a finished game's "Play again". It closes the game,
/// the same as Back, so the person lands on the Games tab to pick another one.
struct GamePlaySomethingElseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            PaeoniaHaptics.selection()
            dismiss()
        } label: {
            Label {
                Text(.gamesPlaySomethingElse)
            } icon: {
                Image(systemName: "chevron.backward")
            }
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .accessibilityIdentifier("games.playSomethingElse")
    }
}
