import SwiftUI

struct PiccanteTurnButtons: View {
    let viewModel: PiccanteViewModel
    let game: RemotePiccanteGame

    var body: some View {
        if viewModel.showsBiteHint {
            Text(.piccanteBiteHint).foregroundStyle(.paeoniaTextSecondary)
        }
        Button {
            Task { await viewModel.act(.bite) }
        } label: {
            Text(.piccanteBiteAction)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .disabled(!viewModel.canAct || viewModel.selected == nil)
        .accessibilityIdentifier("piccante.bite")
        if game.mySniff == nil {
            Button {
                Task { await viewModel.act(.sniff) }
            } label: {
                Label {
                    Text(.piccanteSniffAction)
                } icon: {
                    Image(systemName: "nose")
                }
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .disabled(!viewModel.canSniffSelection)
            .accessibilityIdentifier("piccante.sniff")
        }
    }
}
