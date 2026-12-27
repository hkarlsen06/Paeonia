import SwiftUI

struct WidgetDrawingDescriptionSheet: View {
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    private var isTooLong: Bool { text.unicodeScalars.count > 500 }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        PaeoniaMultilineTextField(text: $text, label: .drawingDescriptionTitle)
                            .accessibilityIdentifier("widgetDrawing.description.text")
                        if isTooLong {
                            Text(.drawingDescriptionTooLong)
                                .foregroundStyle(.paeoniaErrorText)
                        }
                    } footer: {
                        Text(.drawingDescriptionHint)
                    }
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
            }
            .paeoniaGroupedList()
            .navigationTitle(Text(.mediaAccessibilityDrawingDescription))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                PresenceToolbarItem()
                ToolbarItem(placement: .confirmationAction) {
                    PaeoniaToolbarConfirmation(.commonDone) { dismiss() }
                        .disabled(isTooLong)
                        .accessibilityIdentifier("widgetDrawing.description.done")
                }
            }
        }
        .preferredColorScheme(.dark)
        .paeoniaBanner(bannerCenter)
    }
}
