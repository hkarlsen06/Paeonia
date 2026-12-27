import SwiftUI

/// The loads only the other tabs and the badges need (`introGatedLoadKey`) wait until the tabs
/// have arrived: the launch intro is over, Home has its first layout and Home's map has landed.
/// After the first day, or after bringing the couple back, the tabs come in while Paeonia is
/// already open. Those loads then started with the tabs and made Home's fade and the map's
/// flight stutter. The map holds them back for four seconds at most. Arrived tabs stay arrived.
/// Keys the tab bar's loads that wait for the tabs to arrive. Like the plain
/// user key, it leaves out names and photos, so those arriving never restart a load.
struct IntroGatedLoadKey: Hashable {
    var userID: UUID?
    var introComplete: Bool
}

/// Keys a load of one couple's own content, so it starts over when the couple changes.
struct CoupleLoadKey: Hashable {
    var load: IntroGatedLoadKey
    var coupleID: UUID?
}

extension MainTabView {
    /// The loads that only the other tabs and small badges need start once the tabs have
    /// arrived, so Home's first build, its fade and its map's flight have the main thread.
    var introGatedLoadKey: IntroGatedLoadKey {
        IntroGatedLoadKey(userID: identity.currentUserID, introComplete: hasArrived)
    }
}

extension View {
    func tracksTabArrival(isReady: Bool, hasArrived: Binding<Bool>) -> some View {
        modifier(TabArrival(isReady: isReady, hasArrived: hasArrived))
    }
}

/// Reads the map's flight on its own, so the flight starting and landing doesn't rebuild the tabs.
private struct TabArrival: ViewModifier {
    /// The launch intro is over and Home has its first layout.
    let isReady: Bool
    @Binding var hasArrived: Bool
    @Environment(LaunchMapFlight.self) private var launchMapFlight: LaunchMapFlight?
    @State private var flightDeadline: ContinuousClock.Instant?

    private struct Key: Hashable {
        var isReady: Bool
        var isFlying: Bool
    }

    func body(content: Content) -> some View {
        content.task(id: Key(isReady: isReady, isFlying: launchMapFlight?.isPlaying == true)) {
            await settle()
        }
    }

    /// Runs again when the map's flight starts or lands. The limit counts from the first wait.
    private func settle() async {
        guard !hasArrived, isReady else { return }
        if launchMapFlight?.isPlaying == true {
            let deadline = flightDeadline ?? .now + .seconds(4)
            flightDeadline = deadline
            try? await Task.sleep(until: deadline)
            guard !Task.isCancelled else { return }
        }
        hasArrived = true
    }
}
