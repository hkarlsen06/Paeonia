import SwiftUI

/// The switch in the You tab that turns the lock on. The button after its title says what the lock
/// opens with and what it does not cover, and holds how long Paeonia may be left before it locks.
/// Previews and developer flows have no lock, and the row is not shown there.
struct AppLockSettingsRow: View {
    @Environment(AppLockModel.self) private var model: AppLockModel?
    @State private var showsDetails = false

    var body: some View {
        if let model {
            SettingsToggleRow(
                title: .appLockRowTitle,
                systemImage: "lock.fill",
                // Reads the saved setting, so a prompt the person cancels leaves the switch where it was.
                isOn: Binding(get: { model.isEnabled }, set: { set($0, model) }),
                isLoaded: true,
                isSaving: model.isAuthenticating,
                showsDetails: $showsDetails
            ) {
                AppLockDetails(model: model)
            }
            .accessibilityIdentifier("settings.appLock")
            .onAppear { model.refreshCapability() }
        }
    }

    private func set(_ isEnabled: Bool, _ model: AppLockModel) {
        model.refreshCapability()
        // A phone without a passcode has nothing to unlock with, and the details say so.
        guard model.capability.canAuthenticate || model.isEnabled else { return showsDetails = true }
        Task {
            // Spotlight holds nothing while the lock is on, and gets it back when it is off.
            if await model.setEnabled(isEnabled) {
                await SiriEntityIndexer.shared.refresh(force: true)
            }
        }
    }
}

private struct AppLockDetails: View {
    let model: AppLockModel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            if model.capability.canAuthenticate || model.isEnabled {
                Text(.appLockLockWith(model.capability.biometry.name))
                    .font(PaeoniaTypography.bodyEmphasis)
            } else {
                Text(.appLockNoPasscodeTitle)
                    .font(PaeoniaTypography.bodyEmphasis)
                Text(.appLockNoPasscodeMessage)
            }
        }
        .accessibilityElement(children: .combine)
        .onAppear { model.refreshCapability() }

        Text(.appLockFooter)

        if model.isEnabled {
            Divider()
            timeout
        }
    }

    private var timeout: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            Text(.appLockTimeoutLabel)
                .accessibilityHidden(true)
            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Picker(selection: Binding(get: { model.timeout }, set: { model.setTimeout($0) })) {
                ForEach(AppLockTimeout.allCases, id: \.self) { timeout in
                    Text(timeout.title).tag(timeout)
                }
            } label: {
                Text(.appLockTimeoutLabel)
            }
            .labelsHidden()
            .pickerStyle(.menu)
            // The menu's own padding would leave its words short of the text above.
            .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 0 : -PaeoniaSpacing.space12)
            .padding(.leading, dynamicTypeSize.isAccessibilitySize ? -PaeoniaSpacing.space12 : 0)
            .fixedSize()
        }
    }
}
