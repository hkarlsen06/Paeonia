import SwiftUI

struct SoundSettingsRow: View {
    var body: some View {
        NavigationLink {
            SoundSettingsView()
        } label: {
            SettingsMenuLabel(.settingsSoundsTitle, systemImage: "speaker.wave.2.fill")
        }
        .accessibilityIdentifier("settings.sounds")
    }
}

struct SoundSettingsView: View {
    @AppStorage(SoundGroup.app.storageKey) private var appSounds = true
    @AppStorage(SoundGroup.game.storageKey) private var gameSounds = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $appSounds) {
                    Text(.settingsSoundsApp)
                    Text(.settingsSoundsAppHelp)
                }
                .accessibilityIdentifier("settings.sounds.app")
                Toggle(isOn: $gameSounds) {
                    Text(.settingsSoundsGame)
                    Text(.settingsSoundsGameHelp)
                }
                .accessibilityIdentifier("settings.sounds.game")
            }
            .listRowBackground(Color.paeoniaSurfacePrimary)
        }
        .paeoniaGroupedList()
        .toggleStyle(.described)
        .accessibilityIdentifier("settings.sounds.form")
        .navigationTitle(Text(.settingsSoundsTitle))
        .navigationBarTitleDisplayMode(.inline)
    }
}
