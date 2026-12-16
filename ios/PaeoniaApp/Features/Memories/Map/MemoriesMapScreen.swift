import MapKit
import SwiftUI

/// "Our places": the couple's memories on a map, opened from the Memories toolbar.
/// Tapping a pin shows its card, and the cards swipe through every placed memory,
/// newest first. A cluster zooms in, or lists its memories when they share a spot.
/// While no memory has a place, a panel lists the memories with "Add place" buttons,
/// so the screen is never an empty map.
struct MemoriesMapScreen: View {
    let viewModel: MemoriesViewModel
    let currentUserID: UUID?
    /// Guess my spot's guessed rounds, shown as pins next to the memories. Nil leaves them out.
    let gameRounds: GuessMySpotHistoryViewModel?

    @State private var selectedID: UUID?
    @State private var isShowingAll = true
    @State private var fitRequest = 0
    @State private var homeRegion: MKCoordinateRegion?
    @State private var cluster: MemoriesMapCluster?
    @State private var isShowingUnplaced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opened: MemoriesMapDestination?
    /// A memory or round picked in the cluster sheet, opened once the sheet is gone.
    @State private var memoryToOpen: UUID?
    @State private var screenHeight: CGFloat = 800
    /// How tall the card, panel or pill at the bottom is, above the safe area.
    @State private var bottomControlsHeight: CGFloat = 0
    @State private var totalsHeight: CGFloat = 0
    @Namespace private var cardZoom

    /// `initialSelectedID` and `initialCluster` open the screen with a card or a cluster
    /// sheet showing, for developer scenarios and screenshots.
    init(
        viewModel: MemoriesViewModel,
        currentUserID: UUID?,
        gameRounds: GuessMySpotHistoryViewModel? = nil,
        initialSelectedID: UUID? = nil,
        initialCluster: [MemoryMapEntry]? = nil
    ) {
        self.viewModel = viewModel
        self.currentUserID = currentUserID
        self.gameRounds = gameRounds
        _selectedID = State(initialValue: initialSelectedID)
        _cluster = State(initialValue: initialCluster.map { MemoriesMapCluster(ids: $0.map(\.id)) })
        initialFocusIDs = initialCluster.map { Set($0.map(\.id)) }
    }

    /// The scenario's cluster, which the first fit frames so its pin is the one on screen.
    private let initialFocusIDs: Set<UUID>?

    private var content: MemoriesMapContent {
        viewModel.mapContent(rounds: gameRounds?.memoryMapEntries ?? [])
    }

    /// The "Add place" panel, while no memory has a place. Game rounds don't count, but a
    /// picked round pin swaps the panel for its card.
    private func showsEmptyPanel(_ content: MemoriesMapContent) -> Bool {
        content.placedMemories.isEmpty && selectedID == nil
    }

    var body: some View {
        let content = self.content
        GeometryReader { proxy in
            ZStack {
                MemoriesMapView(
                    entries: content.placed,
                    selectedID: $selectedID,
                    isShowingAll: $isShowingAll,
                    fitRequest: fitRequest,
                    emptyRegion: homeRegion,
                    overlayInsets: UIEdgeInsets(
                        top: proxy.safeAreaInsets.top + totalsHeight,
                        left: 0,
                        bottom: proxy.safeAreaInsets.bottom + bottomControlsHeight,
                        right: 0
                    ),
                    onOpen: { open($0, in: content, fromCard: true) },
                    onOpenCluster: { cluster = MemoriesMapCluster(ids: $0.map(\.id)) },
                    initialFocusIDs: initialFocusIDs
                )
                .ignoresSafeArea()

                scrims(content)
            }
            .overlay(alignment: .top) {
                VStack(spacing: 0) { totals(content) }
                    .partnerOverlayRegion(.avoid)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { totalsHeight = $0 }
            }
            .overlay(alignment: .bottom) {
                bottomControls(content, maxPanelHeight: proxy.size.height * 0.5)
                    .partnerOverlayRegion(.controls)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomControlsHeight = $0 }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { screenHeight = $0 }
        .navigationTitle(Text(.memoriesMapTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        // Full screen: the carousel owns the bottom edge. The tabs come back on the way out.
        .toolbarVisibility(.hidden, for: .tabBar)
        .background(Color.paeoniaBackgroundSecondary.ignoresSafeArea())
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: selectedID == nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: content.placed.isEmpty)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isShowingAll)
        .onChange(of: content.placed.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
            // A memory deleted, hidden or moved while its cluster's sheet is open leaves
            // the sheet. The sheet closes once none is left.
            if let cluster, !cluster.ids.contains(where: ids.contains) { self.cluster = nil }
        }
        .sheet(item: $cluster, onDismiss: openPickedMemory) { cluster in
            MemoriesMapClusterSheet(
                entries: content.placed.filter { cluster.ids.contains($0.id) },
                maxHeight: screenHeight * 0.6
            ) { id in
                memoryToOpen = id
                self.cluster = nil
            }
        }
        .sheet(isPresented: $isShowingUnplaced) {
            MemoriesUnplacedSheet(viewModel: viewModel)
        }
        .navigationDestination(item: $opened) { destination in
            let zooms = !reduceMotion && destination.zoomsFromCard
            switch destination.kind {
            case .memory:
                MemoryDetailView(memoryID: destination.id, currentUserID: currentUserID, viewModel: viewModel)
                    .zoomTransition(destination.id, in: cardZoom, enabled: zooms)
                    .analyticsScreen("memory_detail")
            case .guessMySpotRound:
                if let gameRounds, let round = gameRounds.rounds.first(where: { $0.id == destination.id }) {
                    GuessMySpotRoundDetail(round: round, history: gameRounds, showsClose: false)
                        .zoomTransition(destination.id, in: cardZoom, enabled: zooms)
                        .analyticsScreen("guess_my_spot_round")
                }
            }
        }
        .task {
            // The rounds come from the game's cache first, then the server.
            await gameRounds?.load()
            // Read again: the rounds may have just arrived.
            guard self.content.placed.isEmpty else { return }
            homeRegion = await MemoriesMapRegion.home()
        }
        .task {
            await gameRounds?.follow()
        }
    }

    // MARK: - Overlays

    /// Plum fades at the top and bottom keep the title and controls readable, like the
    /// couple map's distance line.
    private func scrims(_ content: MemoriesMapContent) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [.paeoniaBackgroundSecondary, .paeoniaBackgroundSecondary.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 150)
            Spacer(minLength: 0)
            // Only behind controls, so pins near the bottom edge stay bright.
            if !content.placed.isEmpty, selectedID != nil || !content.unplaced.isEmpty {
                LinearGradient(
                    colors: [.paeoniaBackgroundSecondary.opacity(0), .paeoniaBackgroundSecondary.paeoniaShade(.dense)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 180)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func totals(_ content: MemoriesMapContent) -> some View {
        let totals = content.totals
        if totals.isWorthShowing {
            Text(verbatim: totals.line)
                .font(.footnote.weight(.medium))
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space4)
                .background(Color.paeoniaBackgroundSecondary.paeoniaShade(.dense), in: Capsule())
                .padding(.horizontal, PaeoniaSpacing.space16)
                .padding(.vertical, PaeoniaSpacing.space4)
        }
    }

    /// The map keeps clear of these when it frames the pins, and its Maps logo and Legal
    /// link sit just above them. The "show all" button hangs over the row instead of
    /// sizing it, so the logo stays put when the button comes and goes.
    @ViewBuilder
    private func bottomControls(_ content: MemoriesMapContent, maxPanelHeight: CGFloat) -> some View {
        if showsEmptyPanel(content) {
            MemoriesMapEmptyPanel(viewModel: viewModel, records: content.unplaced, maxHeight: maxPanelHeight)
                .transition(panelTransition)
        } else {
            VStack(spacing: PaeoniaSpacing.space12) {
                HStack {
                    if !content.unplaced.isEmpty {
                        unplacedPill(count: content.unplaced.count)
                            .padding(.trailing, PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space8)
                    }
                    Spacer(minLength: 0)
                }
                .overlay(alignment: .bottomTrailing) {
                    if !isShowingAll {
                        showAllButton
                            .transition(reduceMotion ? .opacity : .paeoniaPop)
                    }
                }
                .contentMargins(for: .container, edges: .horizontal)

                if selectedID != nil {
                    MemoriesMapCarousel(
                        entries: content.placed,
                        selectedID: $selectedID,
                        zoomNamespace: reduceMotion ? nil : cardZoom,
                        maxCardHeight: maxPanelHeight * 0.75
                    ) { id in
                        open(id, in: content, fromCard: true)
                    }
                    .transition(panelTransition)
                }
            }
            .padding(.bottom, PaeoniaSpacing.space8)
        }
    }

    private var panelTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    private func unplacedPill(count: Int) -> some View {
        Button {
            isShowingUnplaced = true
        } label: {
            Text(count == 1 ? .memoriesMapUnplacedOne : .memoriesMapUnplaced(count.formatted()))
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .monospacedDigit()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, PaeoniaSpacing.space8)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .background(.paeoniaSurfaceSecondary, in: Capsule())
                .overlay(Capsule().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault))
                .contentShape(Capsule())
        }
        .buttonStyle(.paeoniaPressableRow)
    }

    private var showAllButton: some View {
        Button {
            fitRequest += 1
        } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .accessibilityHidden(true)
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .background(.paeoniaSurfaceSecondary, in: Circle())
                .overlay(Circle().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault))
                .contentShape(Circle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.memoriesMapShowAll))
    }

    private func openPickedMemory() {
        guard let memoryToOpen else { return }
        self.memoryToOpen = nil
        open(memoryToOpen, in: content, fromCard: false)
    }

    /// A memory opens its detail, a round opens the game's round. `fromCard` is true when
    /// the selected card is on screen: a tap on it or on its pin.
    private func open(_ id: UUID, in content: MemoriesMapContent, fromCard: Bool) {
        let kind = content.placed.first { $0.id == id }?.kind ?? .memory
        opened = MemoriesMapDestination(id: id, kind: kind, zoomsFromCard: fromCard)
    }
}

/// What a card or a cluster row opens. A screen opened from the card on screen zooms out of
/// it. One picked in the cluster sheet may have no card on screen, and a zoom without its
/// source cuts in, so it slides in instead. The choice travels with the pushed value,
/// because a `@State` set in the same tap left the push without its zoom.
struct MemoriesMapDestination: Hashable {
    let id: UUID
    let kind: MemoryMapEntryKind
    let zoomsFromCard: Bool
}

/// The memories in a cluster that zooming can't separate. The sheet reads their
/// current state from the timeline, so a change while it is open shows up.
struct MemoriesMapCluster: Identifiable {
    let ids: [UUID]

    var id: [UUID] { ids }
}
