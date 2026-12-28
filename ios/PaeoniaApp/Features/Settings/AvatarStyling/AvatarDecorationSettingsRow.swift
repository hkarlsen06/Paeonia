import SwiftUI

struct AvatarDecorationSettingsRow: View {
    let name: String
    let photoAssetID: UUID?
    var isOutlined = false
    @Environment(\.avatarStyling) private var model
    static let scrollID = "settings.avatarDecoration"

    var body: some View {
        if let model {
            NavigationLink {
                AvatarDecorationPicker(model: model, name: name, photoAssetID: photoAssetID)
            } label: {
                SettingsMenuLabel(.avatarDecorationTitle, systemImage: "sparkles")
            }
            .accessibilityIdentifier("settings.avatarDecoration")
            .id(Self.scrollID)
            .paeoniaRowBackground {
                YouOutline(isShown: isOutlined, cornerRadius: PaeoniaRadius.card - PaeoniaSpacing.space2)
                    .padding(PaeoniaSpacing.space2)
            }
        }
    }
}
