import SwiftUI

/// The first step of a new memory. Without photos the two ways to get one fill the page. With
/// photos they share the last square of the grid.
extension MemoryEditorPhotosField {
    @ViewBuilder var grid: some View {
        if media.isEmpty, loadingCount == 0 {
            VStack(spacing: PaeoniaSpacing.space12) {
                librarySource(isLarge: true).frame(minHeight: 216)
                if camera.isAvailable() { cameraSource(isLarge: true).frame(minHeight: 116) }
            }
        } else {
            LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space12) {
                ForEach(media) { gridItem($0) }
                ForEach(0..<loadingCount, id: \.self) { _ in
                    square { _ in
                        tile.overlay { ProgressView() }
                    }
                    .accessibilityHidden(true)
                }
                sources
            }
        }
    }

    /// Two beside each other on an iPhone and more on an iPad. One at the accessibility text
    /// sizes, so the words on a Live Photo fit.
    private var columns: [GridItem] {
        let size = dynamicTypeSize.isAccessibilitySize ? GridItem.Size.flexible() : .adaptive(minimum: 150)
        return [GridItem(size, spacing: PaeoniaSpacing.space12, alignment: .top)]
    }

    private var tile: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous).fill(.paeoniaSurfacePrimary)
    }

    /// As wide as its column and as tall as it is wide.
    private func square(@ViewBuilder _ content: @escaping (CGFloat) -> some View) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in content(proxy.size.width) }
            }
    }

    private func gridItem(_ item: MemoryDraftMedia) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            square { width in
                stagedThumbnail(item, size: width, cornerRadius: PaeoniaRadius.radius20)
            }
            .overlay(alignment: .bottomLeading) {
                if let clip = item.motion { livePhotoChoice(item, clip: clip) }
            }
            descriptionField(item)
        }
    }

    /// Says whether the Live Photo has sound, and offers the still instead.
    private func livePhotoChoice(_ item: MemoryDraftMedia, clip: PreparedVideo) -> some View {
        Menu {
            Button { useStill(item) } label: { Text(.memoriesEditorLiveStill) }
        } label: {
            HStack(spacing: PaeoniaSpacing.space4) {
                Image(systemName: "livephoto").accessibilityHidden(true)
                Text(soundLabel(item)).multilineTextAlignment(.leading)
            }
            .font(PaeoniaTypography.caption.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
            .paeoniaTapTarget()
        }
        .padding(PaeoniaSpacing.space8)
        .disabled(isSaving)
        .task(id: item.id) { await readSound(of: clip, in: item) }
    }

    @ViewBuilder private var sources: some View {
        let both = VStack(spacing: PaeoniaSpacing.space12) {
            librarySource(isLarge: false)
            if camera.isAvailable() { cameraSource(isLarge: false) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            both
        } else {
            square { _ in both }
        }
    }

    private func librarySource(isLarge: Bool) -> some View {
        source(.memoriesEditorAddPhoto, icon: "photo", isLarge: isLarge) { isLibraryPresented = true }
    }

    private func cameraSource(isLarge: Bool) -> some View {
        source(.memoriesEditorTakePhoto, icon: "camera.fill", isLarge: isLarge) { isCameraRequested = true }
    }

    private func source(
        _ title: LocalizedStringResource, icon: String, isLarge: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: isLarge ? PaeoniaSpacing.space12 : PaeoniaSpacing.space4) {
                Image(systemName: icon)
                    .font(isLarge ? .largeTitle : .title3)
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(isLarge ? PaeoniaTypography.button : PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
            }
            .padding(PaeoniaSpacing.space8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { tile }
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(isSaving)
    }
}
