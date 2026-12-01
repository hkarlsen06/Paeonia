import SwiftUI

/// The way into the photo screen from the Us tab: a small round button on the drawing tile's
/// corner, since both put something on the partner's Home Screen. It goes once the person takes it
/// off from the photo screen, which the You tab still opens.
struct WidgetPhotoHomeButton: View {
    let action: () -> Void

    @AppStorage(WidgetPhotoView.homeButtonHiddenKey) private var isHidden = false

    var body: some View {
        if !isHidden {
            button
        }
    }

    private var button: some View {
        Button(action: action) {
            Image(systemName: "photo.fill")
                .accessibilityHidden(true)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .frame(width: 36, height: 36)
                .background(.paeoniaSurfacePrimary, in: Circle())
                .overlay { Circle().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
                .squishesWhenPressed(anchor: .center)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.paeoniaSquish)
        .accessibilityLabel(Text(.widgetPhotoTitle))
        .accessibilityHint(Text(.widgetPhotoHomeHint))
        .accessibilityIdentifier("home.widgetPhoto")
    }
}
