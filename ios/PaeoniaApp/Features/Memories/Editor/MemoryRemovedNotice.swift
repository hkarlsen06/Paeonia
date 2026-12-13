import SwiftUI
import UIKit

/// Shown in the edit form when the partner deleted the memory. Explains why it can't be
/// saved and offers to copy the typed text first.
struct MemoryRemovedNotice: View {
    let copyableText: String

    @State private var didCopyText = false

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.memoriesEditorRemovedTitle)
                .font(PaeoniaTypography.bodyEmphasis)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(.paeoniaTextPrimary)
            Text(.memoriesEditorRemovedMessage)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            if !copyableText.isEmpty {
                Button {
                    UIPasteboard.general.string = copyableText
                    didCopyText = true
                    PaeoniaHaptics.confirmed()
                } label: {
                    Label {
                        Text(didCopyText ? .memoriesEditorRemovedCopied : .memoriesEditorRemovedCopy)
                    } icon: {
                        Image(systemName: didCopyText ? "checkmark" : "doc.on.doc").accessibilityHidden(true)
                    }
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
            }
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaBackgroundSecondary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        .accessibilityElement(children: .contain)
        .onChange(of: copyableText) { didCopyText = false }
    }
}
