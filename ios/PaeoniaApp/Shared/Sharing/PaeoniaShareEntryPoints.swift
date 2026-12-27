import SwiftUI

extension View {
    /// Presents `PaeoniaShareSheet` for the item. Set the binding to open it.
    func paeoniaShareSheet(item: Binding<PaeoniaShareable?>) -> some View {
        sheet(item: item) { shareable in
            PaeoniaShareSheet(shareable: shareable)
        }
    }

    /// A share button in the trailing toolbar that opens `PaeoniaShareSheet`.
    /// Pass nil while there is nothing to share, such as an empty canvas or a
    /// drawing that has not loaded, and the button stays away. With `keepsPlace` it is
    /// there but off, so the buttons beside it don't move when there is something to share.
    func paeoniaShareToolbar(
        _ shareable: PaeoniaShareable?, keepsPlace: Bool = false, identifier: String = "share.open"
    ) -> some View {
        modifier(PaeoniaShareToolbar(shareable: shareable, keepsPlace: keepsPlace, identifier: identifier))
    }
}

private struct PaeoniaShareToolbar: ViewModifier {
    let shareable: PaeoniaShareable?
    let keepsPlace: Bool
    let identifier: String

    @State private var presented: PaeoniaShareable?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if keepsPlace || shareable != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            PaeoniaHaptics.selection()
                            presented = shareable
                        } label: {
                            Label {
                                Text(shareable?.actionTitle ?? .commonShare)
                            } icon: {
                                Image(systemName: shareable?.actionSymbol ?? "square.and.arrow.up")
                            }
                        }
                        .disabled(shareable == nil)
                        .accessibilityIdentifier(identifier)
                    }
                }
            }
            .paeoniaShareSheet(item: $presented)
    }
}
