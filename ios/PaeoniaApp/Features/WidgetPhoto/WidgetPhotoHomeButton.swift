import SwiftUI

/// The way into the photo screen from the Us tab: a small round button on the drawing tile's
/// corner, since both put something on the partner's Home Screen.
struct WidgetPhotoHomeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "photo.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .frame(width: 36, height: 36)
                .background(.paeoniaSurfacePrimary, in: Circle())
                .overlay { Circle().stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault) }
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.widgetPhotoTitle))
        .accessibilityHint(Text(.widgetPhotoHomeHint))
        .accessibilityIdentifier("home.widgetPhoto")
    }
}
