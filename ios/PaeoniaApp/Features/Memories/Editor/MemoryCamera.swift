import AVFoundation
import SwiftUI
import UIKit

/// The phone's camera and the permission to use it. A developer scenario puts a drawn one here,
/// because a simulator has no camera.
struct MemoryCamera {
    let isAvailable: () -> Bool
    let requestAccess: () async -> Bool
    let viewfinder: (_ onCapture: @escaping (Data) -> Void) -> AnyView

    static let phone = MemoryCamera(
        isAvailable: { DailyCameraPicker.isAvailable },
        requestAccess: { await AVCaptureDevice.requestAccess(for: .video) },
        viewfinder: { AnyView(DailyCameraPicker(onCapture: $0)) }
    )
}

extension EnvironmentValues {
    @Entry var memoryCamera = MemoryCamera.phone
}

extension View {
    /// Opens the camera full screen once `isRequested` turns true, or says how to allow it.
    /// `onClosed` runs when the camera is gone, with or without a photo.
    func memoryCamera(
        isRequested: Binding<Bool>,
        onCapture: @escaping (Data) -> Void,
        onClosed: @escaping () -> Void = {},
        onChooseFromLibrary: @escaping () -> Void
    ) -> some View {
        modifier(MemoryCameraPresentation(
            isRequested: isRequested, onCapture: onCapture, onClosed: onClosed, onChooseFromLibrary: onChooseFromLibrary
        ))
    }
}

private struct MemoryCameraPresentation: ViewModifier {
    @Binding var isRequested: Bool
    let onCapture: (Data) -> Void
    let onClosed: () -> Void
    let onChooseFromLibrary: () -> Void

    @Environment(\.memoryCamera) private var camera
    @Environment(\.openURL) private var openURL
    @State private var isOpen = false
    @State private var isDenied = false

    func body(content: Content) -> some View {
        content
            .task(id: isRequested) {
                guard isRequested else { return }
                let isAllowed = await camera.requestAccess()
                isRequested = false
                if isAllowed { isOpen = true } else { isDenied = true }
            }
            .fullScreenCover(isPresented: $isOpen, onDismiss: onClosed) {
                camera.viewfinder(onCapture).ignoresSafeArea()
            }
            .alert(Text(.storiesComposerCameraDenied), isPresented: $isDenied) {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: { Text(.commonOpenSettings) }
                Button(action: onChooseFromLibrary) { Text(.memoriesEditorAddPhoto) }
                Button(role: .cancel) {} label: { Text(.commonCancel) }
            }
    }
}
