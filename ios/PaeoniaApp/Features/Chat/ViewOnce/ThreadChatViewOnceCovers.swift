import SwiftUI

/// The chat's view-once screens: the camera and editor that send one, and the viewer that opens
/// the partner's. A keep the server refused because the message is gone shows a banner here.
struct ThreadChatViewOnceCovers: ViewModifier {
    let viewModel: ThreadChatViewModel
    @Binding var openedMessage: ThreadChatMessage?
    @Binding var cameraMode: ThreadChatCameraMode?
    let zoomNamespace: Namespace.ID
    let photos: ThreadChatViewOncePhotos
    /// Whether the viewer zooms out of its message. Off under Reduce Motion.
    let zooms: Bool
    /// Called once a photo or video is saved to send, as the camera closes.
    let onSent: () -> Void

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: forgettingPhoto) { message in
                if let attachment = message.attachments?.first {
                    ThreadChatViewOnceViewer(
                        attachment: attachment,
                        preparedPhoto: photos.image(for: message),
                        onOpen: { show in await viewModel.openViewOnce(message, show: show) },
                        onSave: { await viewModel.act(.save, on: current(message)) },
                        onScreenshot: { Task { await viewModel.act(.screenshot, on: current(message)) } },
                        ownsSwipeDown: !zooms
                    )
                    .zoomTransition(message.id, in: zoomNamespace, enabled: zooms)
                }
            }
            .fullScreenCover(item: $cameraMode) { mode in
                ThreadChatViewOnceComposer(
                    chat: viewModel, mode: mode, partnerName: viewModel.participants.partnerName, onSent: onSent
                )
                .presentationBackground(.clear)
            }
            .onReceive(NotificationCenter.default.publisher(for: .threadChatViewOnceGone)) { notification in
                guard let messageID = notification.object as? UUID, viewModel.message(withID: messageID) != nil
                else { return }
                viewModel.showViewOnceGone()
            }
    }

    /// Closing the viewer drops its decoded photo, so an opened one that wasn't kept doesn't
    /// linger in memory.
    private var forgettingPhoto: Binding<ThreadChatMessage?> {
        Binding(
            get: { openedMessage },
            set: { message in
                if message == nil, let openedMessage { photos.forget(openedMessage.id) }
                openedMessage = message
            }
        )
    }

    /// The message as the chat holds it now, after the open that the viewer queued.
    private func current(_ message: ThreadChatMessage) -> ThreadChatMessage {
        viewModel.message(withID: message.id) ?? message
    }
}

/// The story camera and editor, sending to this chat. The destination lives as long as the cover.
struct ThreadChatViewOnceComposer: View {
    let partnerName: String
    let onSent: () -> Void
    @State private var destination: ThreadChatViewOnceDestination

    init(chat: ThreadChatViewModel, mode: ThreadChatCameraMode, partnerName: String, onSent: @escaping () -> Void) {
        self.partnerName = partnerName
        self.onSent = onSent
        _destination = State(initialValue: ThreadChatViewOnceDestination(chat: chat, mode: mode))
    }

    var body: some View {
        StoryComposerView(destination: destination, partnerName: partnerName, onPosted: onSent)
            // The camera covers the chat and never slides with it, so its place for the avatar is its own.
            .environment(\.partnerOverlayTracksSlide, false)
    }
}

struct ThreadChatDeliveryPicker: View {
    @Bindable var camera: ThreadChatViewOnceDestination

    private var selection: LocalizedStringResource {
        camera.mode == .viewOnce ? .chatViewOnceMode : .chatViewOnceKeep
    }

    var body: some View {
        Menu {
            Picker(.chatViewOnceDelivery, selection: $camera.mode) {
                Label(.chatViewOnceKeep, systemImage: "bubble.left").tag(ThreadChatCameraMode.keep)
                Label {
                    Text(.chatViewOnceMode)
                    Text(.chatViewOnceExplanation)
                } icon: {
                    Image(systemName: "eye")
                }
                .tag(ThreadChatCameraMode.viewOnce)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(selection)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(PaeoniaTypography.caption.bold())
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
        }
        .menuIndicator(.hidden)
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityLabel(Text(.chatViewOnceDelivery))
        .accessibilityValue(Text(selection))
        .accessibilityHint(Text(.chatViewOnceExplanation), isEnabled: camera.mode == .viewOnce)
        .accessibilityIdentifier("chat.camera.delivery")
    }
}
