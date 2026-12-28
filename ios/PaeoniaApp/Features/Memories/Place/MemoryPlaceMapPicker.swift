import CoreLocation
import MapKit
import SwiftUI

/// "Choose on the map": the person moves the map under a fixed pin. When the map stops,
/// the spot is named after its city, which is what the place is saved as.
struct MemoryPlaceMapPicker: View {
    /// Where the map starts. Nil starts on the phone's region setting.
    let start: CLLocationCoordinate2D?
    let onPick: (MemoryPlace) -> Void

    @State private var position: MapCameraPosition = .automatic
    @State private var lookup = MemoryPlaceMapModel()

    var body: some View {
        Map(position: $position, interactionModes: [.pan, .zoom])
            .mapStyle(MemoriesMapStyle.swiftUI)
            .environment(\.colorScheme, .dark)
            // Only the person's own moves. The map also reports where it opens and when its frame changes.
            .onMapCameraChange(frequency: .continuous) { context in
                guard position.positionedByUser else { return }
                lookup.move(to: context.region.center, span: context.region.span)
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                guard position.positionedByUser else { return }
                lookup.select(context.region.center, span: context.region.span)
            }
            .overlay {
                pin.allowsHitTesting(false)
            }
            .safeAreaInset(edge: .bottom) { footer.paeoniaBannerBottomEdge() }
            .onAppear { lookup.resume() }
            .onDisappear { lookup.cancel() }
            .navigationTitle(Text(.memoriesPlaceChooseOnMap))
            .navigationBarTitleDisplayMode(.inline)
            .task { await openMap() }
    }

    private func openMap() async {
        if let start {
            let region = MKCoordinateRegion(center: start, latitudinalMeters: 2_000, longitudinalMeters: 2_000)
            position = .region(region)
            lookup.select(start, span: region.span)
        } else if let region = await MemoriesMapRegion.home(), !position.positionedByUser {
            // Nobody means the middle of a country, so nothing is looked up there.
            position = .region(region)
        }
    }

    /// The tip sits on the map's center, which is the spot that's saved. The symbol has 3 points of
    /// room under its tip.
    private var pin: some View {
        Image(systemName: "mappin")
            .font(.system(size: 36, weight: .semibold))
            .foregroundStyle(PaeoniaPalette.petalLight)
            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 4, y: 2)
            .alignmentGuide(VerticalAlignment.center) { $0[.bottom] - 3 }
            .accessibilityHidden(true)
    }

    /// As tall in every state, because the map's center follows the room the footer leaves.
    private var footer: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            // The longest sentence it can show.
            Text(.memoriesPlaceNoName)
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay { status }
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)

            Button {
                if lookup.failure != nil {
                    lookup.retry()
                } else if let place = lookup.place {
                    onPick(place)
                }
            } label: {
                Text(lookup.failure == nil ? .memoriesPlacePickerUse : .commonTryAgain)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .disabled(lookup.failure == nil && lookup.place == nil)
        }
        .padding(PaeoniaSpacing.space16)
        .background(.paeoniaBackgroundElevated)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.bottom, PaeoniaSpacing.space8)
    }

    @ViewBuilder
    private var status: some View {
        if let failure = lookup.failure {
            Text(failure == .offline ? .memoriesPlaceOffline : .memoriesPlaceSearchFailed)
        } else if let place = lookup.place {
            Text(place.nameAndCity).minimumScaleFactor(0.8)
        } else if lookup.isLoading {
            ProgressView()
        } else if lookup.hasNoName {
            Text(.memoriesPlaceNoName)
        } else {
            Text(.memoriesPlacePickerHint)
        }
    }
}
