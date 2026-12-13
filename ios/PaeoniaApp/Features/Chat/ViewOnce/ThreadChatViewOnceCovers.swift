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
                        preparedPhoto: photos.image(for: message.id),
                        onOpen: { await viewModel.act(.open, on: message) },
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
    }
}

struct ThreadChatDeliveryPicker: View {
    @Bindable var camera: ThreadChatViewOnceDestination
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            if dynamicTypeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented)
            }
            if camera.mode == .viewOnce {
                Text(.chatViewOnceExplanation)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var picker: some View {
        Picker(.chatViewOnceDelivery, selection: $camera.mode) {
            Text(.chatViewOnceKeep).tag(ThreadChatCameraMode.keep)
            Text(.chatViewOnceMode).tag(ThreadChatCameraMode.viewOnce)
        }
        .accessibilityIdentifier("chat.camera.delivery")
    }
}
