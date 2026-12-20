import SwiftUI
import UIKit

struct PaeoniaImageViewerPage: View {
    let item: PaeoniaImageViewerItem
    let loadingPreview: UIImage?
    let fadesIn: Bool
    let loader: (@Sendable () async throws -> UIImage?)?
    let isSelected: Bool
    let zoomControls: PaeoniaImageZoomController
    let onZoomStateChanged: (Bool) -> Void
    let onFailureChanged: (Bool) -> Void
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var hasLoadedFullImage: Bool
    @State private var failure: PaeoniaFailure?
    @State private var loadAttempt = 0
    @State private var livePhoto: PaeoniaLivePhotoPlayback?

    init(
        item: PaeoniaImageViewerItem,
        photo: PaeoniaImageViewerItem.Photo,
        isSelected: Bool,
        zoomControls: PaeoniaImageZoomController,
        onZoomStateChanged: @escaping (Bool) -> Void,
        onFailureChanged: @escaping (Bool) -> Void,
        onTap: @escaping () -> Void
    ) {
        self.item = item
        self.loadingPreview = photo.loadingPreview
        self.fadesIn = photo.image == nil && photo.loadingPreview == nil
        self.loader = photo.load
        self.isSelected = isSelected
        self.zoomControls = zoomControls
        self.onZoomStateChanged = onZoomStateChanged
        self.onFailureChanged = onFailureChanged
        self.onTap = onTap
        _image = State(initialValue: photo.image)
        _hasLoadedFullImage = State(initialValue: photo.load == nil)
        _livePhoto = State(initialValue: photo.livePhotoClip.map(PaeoniaLivePhotoPlayback.init(loadClip:)))
    }

    var body: some View {
        ZStack {
            if let image {
                PaeoniaZoomableMediaView(
                    content: .image(image),
                    isActive: isSelected,
                    controls: zoomControls,
                    onZoomStateChanged: onZoomStateChanged,
                    onTap: onTap,
                    // A photo the viewer was handed shows at once. One that loads fades in.
                    fadesIn: fadesIn,
                    livePhoto: livePhoto
                )
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(Text(verbatim: PhotoDescription.label(item.accessibilityText)))
                .accessibilityActions {
                    if let livePhoto {
                        Button { livePhoto.play() } label: { Text(.memoriesLivePhotoPlay) }
                    }
                }
                .accessibilityIdentifier("imageViewer.photo")
                .accessibilityIgnoresInvertColors()
            } else if let failure {
                PaeoniaImageViewerLoadFailure(
                    failure: failure, description: item.accessibilityText,
                    retry: { loadAttempt += 1 }
                )
            } else {
                loading
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true, isEnabled: !isSelected)
        .contentShape(Rectangle())
        .task(id: loadAttempt) { await loadImageIfNeeded() }
        .onChange(of: failure, initial: true) { _, failure in onFailureChanged(failure != nil) }
        .onChange(of: isSelected, initial: true) { _, newValue in
            if newValue {
                livePhoto?.prepare()
            } else {
                onZoomStateChanged(false)
                livePhoto?.stop()
            }
        }
        .onDisappear { livePhoto?.stop() }
    }

    @ViewBuilder private var loading: some View {
        if let loadingPreview {
            Image(uiImage: loadingPreview)
                .resizable()
                .scaledToFit()
                .accessibilityIgnoresInvertColors()
                .accessibilityLabel(Text(.imageViewerLoading))
        } else {
            ProgressView()
                .tint(.white.opacity(0.8))
                .accessibilityLabel(Text(.imageViewerLoading))
        }
    }

    private func loadImageIfNeeded() async {
        guard !hasLoadedFullImage else { return }
        failure = nil
        guard let imageLoader = loader else {
            recordFailureIfEmpty(.other)
            return
        }
        do {
            let loadedImage = try await imageLoader()
            guard !Task.isCancelled else { return }
            if let loadedImage {
                image = loadedImage
                hasLoadedFullImage = true
            } else {
                recordFailureIfEmpty(.other)
            }
        } catch {
            guard !Task.isCancelled else { return }
            recordFailureIfEmpty(PaeoniaFailure(error))
        }
    }

    private func recordFailureIfEmpty(_ newFailure: PaeoniaFailure) {
        if image == nil { failure = newFailure }
    }
}

/// A GIF's page. It plays one frame at a time and does not zoom.
struct PaeoniaAnimatedImageViewerPage: View {
    let item: PaeoniaImageViewerItem
    let loader: @Sendable () async throws -> Data?
    let isSelected: Bool
    let onFailureChanged: (Bool) -> Void
    let onTap: () -> Void

    @State private var data: Data?
    @State private var failure: PaeoniaFailure?
    @State private var loadAttempt = 0

    var body: some View {
        ZStack {
            if let data {
                // The tap only hides the viewer's buttons, which assistive technology keeps on screen.
                // swiftlint:disable:next accessibility_trait_for_button
                AnimatedImageView(
                    id: item.id,
                    data: data,
                    accessibilityLabel: Text(verbatim: PhotoDescription.label(item.accessibilityText)),
                    contentMode: .fit
                )
                .accessibilityIdentifier("imageViewer.photo")
                .accessibilityIgnoresInvertColors()
                .onTapGesture(perform: onTap)
            } else if let failure {
                PaeoniaImageViewerLoadFailure(
                    failure: failure, description: item.accessibilityText,
                    retry: { loadAttempt += 1 }
                )
            } else {
                ProgressView()
                    .tint(.white.opacity(0.8))
                    .accessibilityLabel(Text(.imageViewerLoading))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true, isEnabled: !isSelected)
        .contentShape(Rectangle())
        .task(id: loadAttempt) { await load() }
        .onChange(of: failure, initial: true) { _, failure in onFailureChanged(failure != nil) }
    }

    private func load() async {
        guard data == nil else { return }
        failure = nil
        do {
            let loaded = try await loader()
            guard !Task.isCancelled else { return }
            if let loaded { data = loaded } else { failure = .other }
        } catch {
            guard !Task.isCancelled else { return }
            failure = PaeoniaFailure(error)
        }
    }
}
