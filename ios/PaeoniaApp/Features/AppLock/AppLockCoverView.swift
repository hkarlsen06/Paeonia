import SwiftUI

/// What the cover window shows. It continues the launch screen (the petal mark
/// centered on plum, in the same place), so opening a locked app has no jump.
/// The mark never moves. The title and the button fade in over their own room
/// when the person has to unlock by hand, and the error has its room from the
/// start. A shield for the app switcher is the mark alone.
struct AppLockCoverView: View {
    let model: AppLockModel

    /// Half of the petals, which are 64 pt tall in an image with a wide clear margin, and the air under them.
    private static let markRoom = 32 + PaeoniaSpacing.space24

    /// Until the cover leaves, also after the unlock, so they fade with it and not before it.
    private var showsControls: Bool { model.isCovering && model.needsUnlockByHand }

    var body: some View {
        ZStack {
            // Centered on the full screen like the system launch screen.
            ZStack {
                Color.paeoniaBackgroundPrimary
                Image(.paeoniaLaunchPetalMark).accessibilityHidden(true)
            }
            .ignoresSafeArea()

            PaeoniaAroundMark(clearance: Self.markRoom) { words } action: { button }
                .allowsHitTesting(showsControls)
        }
        .animation(PaeoniaMotion.stateChange, value: showsControls)
        .animation(PaeoniaMotion.stateChange, value: model.lastUnlockFailed)
        .onChange(of: model.lastUnlockFailed) { _, failed in
            guard failed else { return }
            PaeoniaHaptics.validationError()
            AccessibilityNotification.Announcement(String(localized: .appLockUnlockFailed)).post()
        }
        .preferredColorScheme(.dark)
    }

    private var words: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(.appLockTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
                .opacity(showsControls ? 1 : 0)
                .accessibilityHidden(!model.isLocked)

            Text(.appLockUnlockFailed)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .opacity(showsControls && model.lastUnlockFailed ? 1 : 0)
                .accessibilityHidden(!showsControls || !model.lastUnlockFailed)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var button: some View {
        Button {
            Task { await model.unlock() }
        } label: {
            Label {
                Text(.appLockUnlockButton(model.capability.biometry.name))
            } icon: {
                Image(systemName: model.capability.biometry.systemImage)
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .opacity(showsControls ? 1 : 0)
        .accessibilityHidden(!showsControls)
    }
}

#if DEBUG
#Preview("Locked") {
    AppLockCoverView(model: AppLockModel(
        store: UserDefaultsAppLockStore(defaults: UserDefaults(suiteName: "AppLockPreview") ?? .standard),
        authenticator: LocalAuthenticationAppLockAuthenticator()
    ))
}
#endif
