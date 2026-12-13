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
            PiccanteSniffButton(viewModel: viewModel)
        }
    }
}

/// A sniff waits for the private answer from the server. Keep its button in place while it loads.
struct PiccanteSniffButton: View {
    let viewModel: PiccanteViewModel
    var inList = false
    @State private var isRequesting = false

    var body: some View {
        Group {
            if inList {
                Button(action: sniff) {
                    Text(.piccanteSniffAction)
                        .modifier(PaeoniaButtonLoadingModifier(
                            isLoading: isRequesting, spinnerColor: .paeoniaTextPrimary
                        ))
                }
                .accessibilityIdentifier("piccante.controls.sniff")
            } else {
                Button(action: sniff) {
                    Label(.piccanteSniffAction, systemImage: "nose")
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isRequesting))
                .accessibilityIdentifier("piccante.sniff")
            }
        }
        .disabled(isRequesting || !viewModel.canSniffSelection)
    }

    private func sniff() {
        guard !isRequesting, viewModel.canSniffSelection else { return }
        isRequesting = true
        Task {
            await viewModel.act(.sniff)
            isRequesting = false
        }
    }
}
