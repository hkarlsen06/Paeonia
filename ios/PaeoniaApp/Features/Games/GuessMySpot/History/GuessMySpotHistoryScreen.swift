import MapKit
import SwiftUI

/// "Our guesses": one map with a pin for every guessed round, at the real spot, in the
/// sender's color. Pins that would overlap at the zoom show as one pin with a count.
/// A pin opens its round. A cluster zooms in, or lists its rounds when they all
/// share one spot. The records float over the top.
struct GuessMySpotHistoryScreen: View {
    @Bindable var viewModel: GuessMySpotHistoryViewModel

    @State private var camera = GuessMySpotCamera.world
    @State private var span: MKCoordinateSpan?
    @State private var selected: RemoteGuessMySpotRound?
    @State private var oneSpot: GuessMySpotCluster?
    @State private var hasFramed = false
    @State private var mapSize: CGSize = .zero
    /// How far the records card covers the map's top.
    @State private var recordsHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            // The spinner, a failure, the empty state and the list crossfade.
            .animation(PaeoniaMotion.stateChange, value: viewModel.isLoading)
            .animation(PaeoniaMotion.stateChange, value: viewModel.loadFailure)
            .animation(PaeoniaMotion.stateChange, value: viewModel.rounds.isEmpty)
            .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
            .navigationTitle(Text(.guessMySpotHistoryTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .preferredColorScheme(.dark)
            // A swipe on the map pans it. Only the left edge goes back.
            .background(GameEdgeSwipeOnly())
            .task { await viewModel.load() }
            .task { await viewModel.follow() }
            .sheet(item: $selected) { round in
                NavigationStack {
                    GuessMySpotRoundDetail(round: round, history: viewModel)
                }
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $oneSpot) { cluster in
                GuessMySpotSpotSheet(
                    rounds: cluster.roundIDs.compactMap { id in viewModel.rounds.first { $0.id == id } },
                    history: viewModel
                )
                .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .accessibilityIdentifier("guessMySpot.history")
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.rounds.isEmpty {
            map
        } else if viewModel.isLoading {
            GameLoadingIndicator()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            PaeoniaScreenScroll {
                emptyOrFailed
                    .contentMargins(for: .container, edges: .horizontal)
                    .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            }
        }
    }

    @ViewBuilder
    private var emptyOrFailed: some View {
        if let failure = viewModel.loadFailure {
            PaeoniaLoadFailureView(
                failure: failure,
                offlineMessage: .guessMySpotHistoryOfflineMessage,
                failedMessage: .guessMySpotHistoryFailedMessage
            ) {
                Button {
                    Task { await viewModel.load() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
        } else {
            PaeoniaEmptyStateView(
                title: .guessMySpotHistoryEmptyTitle,
                message: .guessMySpotHistoryEmptyMessage,
                systemImage: "map"
            )
        }
    }

    // MARK: Map

    private var clusters: [GuessMySpotCluster] {
        let items = viewModel.rounds.compactMap { round in round.spot.map { (id: round.id, spot: $0) } }
        // Before the camera reports its span, every round stands alone.
        return GuessMySpotClustering.clusters(
            items,
            latitudeDelta: span?.latitudeDelta ?? 0,
            longitudeDelta: span?.longitudeDelta ?? 0
        )
    }

    private var map: some View {
        let clusters = clusters
        return GuessMySpotMap(
            position: $camera,
            pins: clusters.compactMap(pin),
            coveredTop: viewModel.records == nil ? 0 : recordsHeight,
            onPinTap: { id in open(clusters.first { $0.id.uuidString == id }) },
            onCameraChange: { span = $0.region.span }
        )
        .ignoresSafeArea(edges: .bottom)
        .onGeometryChange(for: CGSize.self) { $0.size } action: {
            mapSize = $0
            frameAllRounds()
        }
        .overlay(alignment: .top) {
            if let records = viewModel.records {
                GuessMySpotRecordsCard(
                    records: records,
                    score: viewModel.score,
                    places: viewModel.rounds.count,
                    me: viewModel.me,
                    partner: viewModel.partner
                )
                .partnerOverlayRegion(.avoid)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { recordsHeight = $0 }
            }
        }
        .onChange(of: viewModel.rounds.map(\.id), initial: true) { _, _ in frameAllRounds() }
    }

    /// Every pin in view once the map has its size and the rounds are here.
    private func frameAllRounds() {
        guard !hasFramed, mapSize != .zero, !viewModel.rounds.isEmpty else { return }
        hasFramed = true
        camera = framed(GuessMySpotCamera.framing(viewModel.rounds.compactMap(\.spot)))
    }

    /// `position` under the records card. The camera keeps that room itself, because a
    /// map with safe area padding draws inside it for its first frames when it opens cold.
    private func framed(_ position: MapCameraPosition) -> MapCameraPosition {
        let insets = EdgeInsets(top: 130, leading: 0, bottom: 0, trailing: 0)
        return GuessMySpotCamera.filling(position, size: mapSize, insets: insets)
    }

    /// One round opens. Rounds at one spot list. Anything else zooms in until it splits.
    private func open(_ cluster: GuessMySpotCluster?) {
        guard let cluster else { return }
        if cluster.count == 1 {
            selected = viewModel.rounds.first { $0.id == cluster.id }
        } else if cluster.isOneSpot {
            oneSpot = cluster
        } else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 0.6)) {
                // Its spots are over 300 m apart, so a 500 m minimum always splits it.
                camera = framed(GuessMySpotCamera.framing(cluster.spots, minimumMeters: 500))
            }
        }
    }

    private func pin(for cluster: GuessMySpotCluster) -> GuessMySpotMap.Pin? {
        guard let newest = viewModel.rounds.first(where: { $0.id == cluster.id }) else { return nil }
        let label: String
        if cluster.count > 1 {
            label = String(localized: .guessMySpotHistoryPlaces(cluster.count))
        } else {
            let place = newest.placeName ?? String(localized: .guessMySpotHistorySomewhere)
            label = [place, GuessMySpotText.takenOn(newest.takenOn)].compactMap(\.self).joined(separator: ", ")
        }
        return GuessMySpotMap.Pin(
            id: cluster.id.uuidString,
            coordinate: cluster.coordinate,
            style: viewModel.style(of: newest.senderUserID),
            count: cluster.count,
            label: label
        )
    }
}
