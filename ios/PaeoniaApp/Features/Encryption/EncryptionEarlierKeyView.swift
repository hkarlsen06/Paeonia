import SwiftUI

/// The offer holds only which two key records were checked. The coordinator
/// reads them again on confirmation in case iCloud or another device changed.
struct EncryptionEarlierKeyView: View {
    let offer: EncryptionAccessState.EarlierKey
    let model: EncryptionScreenModel
    @State private var selection: EncryptionAccessState.EarlierKey?
    @Environment(\.encryptionCentered) private var centered

    private var replacing: Bool { offer.method == .replace }
    private var label: LocalizedStringResource { replacing ? .encryptionOlderReplace : .encryptionOlderCombine }

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: PaeoniaSpacing.space8) {
            Text(replacing ? .encryptionOlderReplaceDetail : .encryptionOlderCombineDetail)
                .font(PaeoniaTypography.body)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                selection = offer
            } label: {
                Label {
                    Text(label)
                        .font(PaeoniaTypography.bodyEmphasis)
                } icon: {
                    Image(systemName: "key.horizontal")
                }
                .foregroundStyle(.paeoniaAccentPrimary)
                .paeoniaTapTarget()
            }
            .buttonStyle(.plain)
            .disabled(model.isWorking || model.needsConnection)
            .accessibilityIdentifier("encryption.earlierKey")
        }
        .alert(Text(label), isPresented: Binding(
            get: { selection == offer }, set: { if !$0 { selection = nil } }
        ), presenting: selection) { selected in
            Button(role: selected.method == .replace ? .destructive : nil) {
                model.run(.recoverEarlier(selected))
            } label: {
                Text(label)
            }
            .accessibilityIdentifier("encryption.earlierKey.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: { selected in
            Text(selected.method == .replace ? .encryptionOlderReplaceConfirm : .encryptionOlderCombineConfirm)
        }
    }
}
