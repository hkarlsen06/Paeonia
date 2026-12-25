import SwiftUI

/// Explains what sharing the location means before iOS asks for access.
/// Choosing "Not now" is final for automatic prompts in this relationship;
/// sharing remains available from Settings. Both answers look the same and
/// are equally easy to pick, because the law asks for a free choice.
struct LocationSharingPrimerView: View {
    let partnerName: String
    let onShare: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        PaeoniaPrimerLayout(
            title: .locationPermissionPrimerTitle,
            points: points,
            footnote: .locationPermissionPrimerFootnote
        ) { compact in
            PaeoniaSymbolBadge(systemName: "location.fill", compact: compact)
        } actions: {
            Button(action: onShare) {
                Text(.locationPermissionPrimerShare)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            Button(action: onNotNow) {
                Text(.locationPermissionPrimerNotNow)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var points: [PaeoniaPoint] {
        [
            PaeoniaPoint(
                symbol: "mappin.and.ellipse",
                title: .locationPermissionPrimerExactTitle(partnerName),
                detail: .locationPermissionPrimerExactDetail
            ),
            PaeoniaPoint(
                symbol: "cloud.sun.fill",
                title: .locationPermissionPrimerWeatherTitle(partnerName),
                detail: .locationPermissionPrimerWeatherDetail
            ),
            PaeoniaPoint(
                symbol: "calendar",
                title: .locationPermissionPrimerTogetherTitle,
                detail: .locationPermissionPrimerTogetherDetail
            ),
        ]
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            LocationSharingPrimerView(
                partnerName: "Robin",
                onShare: {},
                onNotNow: {}
            )
        }
        .preferredColorScheme(.dark)
}
#endif
