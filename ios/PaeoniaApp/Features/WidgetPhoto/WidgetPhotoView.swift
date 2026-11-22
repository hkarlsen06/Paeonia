import PhotosUI
import SwiftUI

/// The photo on each partner's Home Screen widget. The top shows the photo on the partner's
/// widget, which this person can change or take off. The bottom shows the one the partner
/// put on theirs, which they can save or report.
struct WidgetPhotoView: View {
    /// Whether the photo button shows on the Us tab's drawing tile. The person can take it off from
    /// this screen when it opened from that button, and the screen stays in More.
    static let homeButtonHiddenKey = "paeonia.widgetPhoto.homeButtonHidden"

    @State var viewModel: WidgetPhotoViewModel
    let partnerName: String
    let partnerUserID: UUID?
    var onReportedAndLeft: () -> Void = {}
    /// Opened from the Us tab's button, so the toolbar offers to take that button off.
    var offersHidingHomeButton = false

    @AppStorage(Self.homeButtonHiddenKey) private var homeButtonHidden = false
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    @State private var pickerItem: PhotosPickerItem?
    @State private var isLibraryPresented = false
    @State private var isCameraPresented = false
    @State private var isRemoveConfirmationPresented = false
    @State private var reportTarget: PrivacyReportTarget?
    /// The partner's photo once it loaded, for Save.
    @State private var partnerImage: UIImage?

    var body: some View {
        Group {
            if viewModel.photos == nil, let failure = viewModel.loadFailure {
                PaeoniaLoadFailureView(failure: failure, offlineMessage: .widgetPhotoLoadOffline) {
                    Button(String(localized: .commonTryAgain)) {
                        Task { await viewModel.refresh() }
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                }
            } else {
                ScrollView {
                    VStack(spacing: PaeoniaSpacing.space20) {
                        mineSection
                        theirsSection
                    }
                    .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                    .padding(.vertical, PaeoniaSpacing.space24)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .background(.paeoniaBackgroundPrimary)
        .navigationTitle(Text(.widgetPhotoTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if offersHidingHomeButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: hideHomeButton) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text(.widgetPhotoHideHomeButton))
                    .accessibilityIdentifier("widgetPhoto.hideHomeButton")
                }
            }
        }
        .task { await viewModel.run() }
        .task { await DeliveredNotifications.clear(types: ["widget_photo_updated"]) }
        .onChange(of: pickerItem) { _, item in choose(item) }
        .fullScreenCover(isPresented: $isCameraPresented) {
            DailyCameraPicker { data in
                Task { await viewModel.choose(data) }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog(
            Text(.widgetPhotoRemoveConfirmTitle(partnerName)),
            isPresented: $isRemoveConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(String(localized: .widgetPhotoRemove), role: .destructive) {
                Task { await viewModel.remove() }
            }
        }
        .navigationDestination(item: $reportTarget) { target in
            if let partnerUserID {
                ReportAndLeaveView(
                    partnerUserID: partnerUserID,
                    partnerName: partnerName,
                    reportTarget: target,
                    onReportedAndLeft: onReportedAndLeft
                )
            }
        }
        .analyticsScreen("widget_photo")
    }

    /// Takes the button off the Us tab, says where the screen is now, and goes back.
    private func hideHomeButton() {
        homeButtonHidden = true
        bannerCenter?.show(.info(message: String(localized: .widgetPhotoHomeButtonHidden)))
        dismiss()
    }

    // MARK: The photo on the partner's widget

    private var mineSection: some View {
        WidgetPhotoCard(title: Text(.widgetPhotoMineHeader(partnerName))) {
            if let choice = viewModel.choice {
                chosenPhoto(choice)
            } else if let mine = viewModel.photos?.fromMe {
                minePhoto(mine)
            } else {
                WidgetPhotoPlaceholder(systemImage: "photo.badge.plus")
                    .frame(maxWidth: .infinity)
                WidgetPhotoNote(text: Text(.widgetPhotoMineEmpty(partnerName)))
                pickMenu(title: .widgetPhotoChoose)
            }
            if viewModel.choiceUnreadable {
                WidgetPhotoNote(text: Text(.widgetPhotoUnreadable), isProblem: true)
            }
        }
    }

    /// The photo this person put on the partner's widget, with Change and Take off.
    @ViewBuilder
    private func minePhoto(_ mine: RemoteWidgetPhoto) -> some View {
        WidgetPhotoAssetImage(
            mediaAssetID: mine.mediaAssetID,
            sentImage: viewModel.sentImages[mine.mediaAssetID]
        )
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(Text(.widgetPhotoMineAccessibility(partnerName)))
        .accessibilityAddTraits(.isImage)
        HStack(spacing: PaeoniaSpacing.space12) {
            pickMenu(title: .widgetPhotoChange)
            Button(String(localized: .widgetPhotoRemove)) { isRemoveConfirmationPresented = true }
                .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: viewModel.activity == .removing))
                .disabled(viewModel.isBusy)
                .accessibilityIdentifier("widgetPhoto.remove")
        }
        if let failure = viewModel.removeFailure {
            WidgetPhotoNote(text: Text(Self.removeFailureText(failure)), isProblem: true)
        }
    }

    /// The chosen photo in the widget's shape, with Send. A failed send keeps it here.
    @ViewBuilder
    private func chosenPhoto(_ choice: WidgetPhotoViewModel.Choice) -> some View {
        WidgetPhotoFrame(image: choice.image)
            .frame(maxWidth: .infinity)
        WidgetPhotoNote(text: Text(.widgetPhotoPreviewCaption(partnerName)))
        if let failure = viewModel.sendFailure {
            WidgetPhotoNote(text: Text(Self.sendFailureText(failure)), isProblem: true)
        }
        Button(String(localized: Self.sendTitle(afterFailure: viewModel.sendFailure != nil))) {
            Task { await viewModel.send() }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.activity == .sending))
        .disabled(viewModel.isBusy)
        .accessibilityIdentifier("widgetPhoto.send")
        Button(String(localized: .commonCancel)) { viewModel.cancelChoice() }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .disabled(viewModel.isBusy)
            .frame(maxWidth: .infinity)
    }

    /// Choose from the library, or take one with the camera where the phone has one.
    private func pickMenu(title: LocalizedStringResource) -> some View {
        Menu {
            Button(String(localized: .widgetPhotoChooseFromLibrary), systemImage: "photo.on.rectangle") {
                isLibraryPresented = true
            }
            if DailyCameraPicker.isAvailable {
                Button(String(localized: .widgetPhotoTakePhoto), systemImage: "camera") {
                    isCameraPresented = true
                }
            }
        } label: {
            Text(title)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.activity == .preparing))
        .disabled(viewModel.isBusy)
        .photosPicker(
            isPresented: $isLibraryPresented,
            selection: $pickerItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .accessibilityIdentifier("widgetPhoto.choose")
    }

    // MARK: The photo on this person's widget

    private var theirsSection: some View {
        WidgetPhotoCard(title: Text(.widgetPhotoTheirsHeader)) {
            if let theirs = viewModel.photos?.fromPartner {
                theirPhoto(theirs)
            } else {
                HStack(spacing: PaeoniaSpacing.space16) {
                    WidgetPhotoPlaceholder(systemImage: "photo", isCompact: true)
                    WidgetPhotoNote(text: Text(.widgetPhotoTheirsEmpty(partnerName)))
                }
            }
            Divider()
                .overlay(.paeoniaBorder)
            PaeoniaPointRow(point: PaeoniaPoint(
                symbol: "apps.iphone.badge.plus",
                title: .widgetPhotoAddWidgetTitle,
                detail: .widgetPhotoAddWidgetDetail
            ))
        }
    }

    /// The photo the partner put on this person's widget, with Save and Report.
    @ViewBuilder
    private func theirPhoto(_ theirs: RemoteWidgetPhoto) -> some View {
        WidgetPhotoAssetImage(mediaAssetID: theirs.mediaAssetID) { partnerImage = $0 }
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityLabel(Text(.widgetPhotoTheirsAccessibility(theirs.senderName ?? partnerName)))
            .accessibilityAddTraits(.isImage)
        HStack(spacing: PaeoniaSpacing.space12) {
            if let partnerImage {
                // The images here are the shared item and its preview, not something on screen.
                // swiftlint:disable accessibility_label_for_image
                ShareLink(
                    item: Image(uiImage: partnerImage),
                    preview: SharePreview(Text(.widgetPhotoTitle), image: Image(uiImage: partnerImage))
                ) {
                // swiftlint:enable accessibility_label_for_image
                    Text(.widgetPhotoSave)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
            }
            Button(String(localized: .widgetPhotoReport)) {
                reportTarget = .mediaAsset(assetID: theirs.mediaAssetID)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .disabled(partnerUserID == nil)
        }
        .frame(maxWidth: .infinity)
    }

    // Offline copy only for a phone without a connection (`PaeoniaFailure`).
    private static func sendFailureText(_ failure: PaeoniaFailure) -> LocalizedStringResource {
        failure == .offline ? .widgetPhotoSendFailedOffline : .widgetPhotoSendFailed
    }

    private static func removeFailureText(_ failure: PaeoniaFailure) -> LocalizedStringResource {
        failure == .offline ? .widgetPhotoRemoveFailedOffline : .widgetPhotoRemoveFailed
    }

    private static func sendTitle(afterFailure: Bool) -> LocalizedStringResource {
        afterFailure ? .commonTryAgain : .widgetPhotoSend
    }

    private func choose(_ item: PhotosPickerItem?) {
        guard let item else { return }
        pickerItem = nil
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            await viewModel.choose(data)
        }
    }
}
