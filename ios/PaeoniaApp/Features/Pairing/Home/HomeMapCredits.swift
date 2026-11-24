import SwiftUI

/// Who made Home's map, which OpenStreetMap's and OpenMapTiles' licences ask Paeonia to show.
/// OpenStreetMap's attribution guidelines want a credit people see without tapping anything,
/// and allow one shown at startup that then fades, as long as the licences stay easy to find.
/// The line above the tab bar (`homeMapCreditLine`) is the first, and More > Licences, which
/// links each one (`LicencesView`), is the second.
nonisolated enum HomeMapCredit: CaseIterable, Identifiable {
    case openStreetMap
    case openFreeMap
    case openMapTiles

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .openStreetMap: .settingsLicencesMapOpenStreetMap
        case .openFreeMap: .settingsLicencesMapOpenFreeMap
        case .openMapTiles: .settingsLicencesMapOpenMapTiles
        }
    }

    var url: URL? {
        switch self {
        case .openStreetMap: URL(string: "https://www.openstreetmap.org/copyright")
        case .openFreeMap: URL(string: "https://openfreemap.org")
        case .openMapTiles: URL(string: "https://openmaptiles.org")
        }
    }
}

extension EnvironmentValues {
    /// A sheet or cover is over Home: one from the tab view, such as today's question when it
    /// opens by itself, or one from Home's cards.
    @Entry var homeIsCovered = false
}

extension View {
    /// Credits the map in a line just above the tab bar once after the app opens, when the map
    /// first shows with nothing over it. It stays five seconds, or until the first finger on the
    /// open map (`HomeMapExplorer.openMapTouches`). The banner, a call or the partner's avatar taking that
    /// strip, or something covering Home, puts it away until it can show again. Coming back
    /// from the background does not show it again. Put it on Home's scroll view, whose bottom
    /// safe area ends at the tab bar.
    func homeMapCreditLine(isMapShown: Bool, explorer: HomeMapExplorer) -> some View {
        modifier(HomeMapCreditLine(isMapShown: isMapShown, explorer: explorer))
    }

}

extension HomeMapLayout {
    /// The map is in front for its credit: it has drawn, from the network or from tiles saved
    /// on the phone, and the partner's details do not cover it. The world preview shows only
    /// while the map answers (`mapOpacity`).
    func creditsMap(_ couple: HomeMapCouple?) -> Bool {
        mapTiles.hasDrawn && !isShowingMapDetails
            && (couple != nil || showsMapPreview && mapTiles.tiles == .available)
    }
}

/// Whether the person has had the credit's five seconds, or touched the map while it showed,
/// since the app opened. Scenario screenshots start with it seen (`scripts/scenario-screenshot`),
/// so the line never lands in one half faded.
@MainActor
private enum HomeMapCreditSeen {
    #if DEBUG
    static var value = UserDefaults.standard.bool(forKey: "paeonia-scenario-map-credit-seen")
    #else
    static var value = false
    #endif
}

private struct HomeMapCreditLine: ViewModifier {
    let isMapShown: Bool
    let explorer: HomeMapExplorer

    @Environment(\.launchContentRevealed) private var launchContentRevealed
    @Environment(\.launchIntroComplete) private var launchIntroComplete
    @Environment(\.homeIsCovered) private var homeIsCovered
    @Environment(LaunchMapFlight.self) private var launchMapFlight: LaunchMapFlight?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?
    @Environment(CallCenter.self) private var callCenter: CallCenter?
    @Environment(PartnerPresenceModel.self) private var presence: PartnerPresenceModel?
    @Environment(CallStarter.self) private var callStarter: CallStarter?
    @State private var isOnScreen = false
    @State private var wasSeen = HomeMapCreditSeen.value

    private static let shownFor: Duration = .seconds(5)

    /// Something else wants the strip above the tab bar.
    private var stripIsTaken: Bool {
        bannerCenter?.content != nil
            || callCenter?.session != nil
            || presence.map { $0.mode.isExpanded || $0.mode.shownNotice != nil } == true
    }

    /// Asking when to talk tonight, or planning a call, which a talk notification can open.
    private var callSheetIsUp: Bool {
        callStarter?.tonightAsk != nil || callStarter?.planEditor != nil
    }

    /// After the launch screen has faded and the map has flown in, so all five seconds show. The
    /// flight can start after the intro, when the places arrive late.
    private var isShowing: Bool {
        !wasSeen && isMapShown && isOnScreen && launchContentRevealed && launchIntroComplete
            && launchMapFlight?.isPlaying != true
            && scenePhase == .active && !homeIsCovered && !callSheetIsUp && !AppLockModel.shared.isCovering
            && !stripIsTaken
    }

    func body(content: Content) -> some View {
        content
            // Over the page, not in a bar: a bar's scroll edge blurred the cards' labels above it.
            // The strip above the tab bar is usually empty, and the shadow keeps the words
            // readable over a card that a longer page pushes down into it.
            .overlay(alignment: .bottom) {
                ZStack {
                    if isShowing {
                        line.transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isShowing)
            }
            // Stops reading the touches once seen, so later taps on the map leave this alone.
            .onChange(of: wasSeen ? 0 : explorer.openMapTouches) {
                if isShowing { markSeen() }
            }
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            // Starts over each time it shows again, so a line put away early still gets its time.
            .task(id: isShowing) {
                guard isShowing else { return }
                try? await Task.sleep(for: Self.shownFor)
                guard !Task.isCancelled else { return }
                markSeen()
            }
    }

    private var line: some View {
        Text(.homeMapCreditsLine)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
            // Wraps at large text sizes rather than cutting off a name.
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .padding(.vertical, PaeoniaSpacing.space4)
    }

    private func markSeen() {
        HomeMapCreditSeen.value = true
        wasSeen = true
    }
}
