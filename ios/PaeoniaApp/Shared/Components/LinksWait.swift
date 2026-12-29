import SwiftUI

extension View {
    /// Notifications, banners, widgets and Siri open nothing while this form is on screen and
    /// `isUnsaved` is true. The newest link opens after that (`UnsavedForms`).
    func linksWait(while isUnsaved: Bool) -> some View {
        modifier(LinksWait(isUnsaved: isUnsaved))
    }
}

private struct LinksWait: ViewModifier {
    let isUnsaved: Bool
    @Environment(\.isUnderCoupleChat) private var isUnderCoupleChat
    @State private var form = UnsavedForm()

    func body(content: Content) -> some View {
        content
            .onChange(of: isUnsaved, initial: true) { _, isUnsaved in form.isUnsaved = isUnsaved }
            .onChange(of: isUnderCoupleChat, initial: true) { _, isCovered in form.isCovered = isCovered }
            .onAppear { form.isOnScreen = true }
            .onDisappear { form.isOnScreen = false }
    }
}
