import SwiftUI

/// The photo screen's place in the You tab, which stays when the person takes the button off the Us tab.
struct WidgetPhotoSettingsRow: View {
    let currentUserID: UUID?
    let coupleID: UUID
    let partnerUserID: UUID
    let partnerName: String
    let onReportedAndLeft: () -> Void

    var body: some View {
        NavigationLink {
            WidgetPhotoView(
                viewModel: WidgetPhotoViewModel(ownerUserID: currentUserID, coupleID: coupleID),
                partnerName: partnerName,
                partnerUserID: partnerUserID,
                onReportedAndLeft: onReportedAndLeft
            )
        } label: {
            SettingsMenuLabel(.widgetPhotoTitle, systemImage: "photo.on.rectangle")
        }
    }
}
