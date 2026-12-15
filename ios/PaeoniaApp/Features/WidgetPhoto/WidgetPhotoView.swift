import PhotosUI
import SwiftUI

/// The photo on each partner's Home Screen widget. The top shows the photo on the partner's
/// widget, which this person can change or take off. The bottom shows the one the partner
/// put on theirs, which they can save or report.
struct WidgetPhotoView: View {
    /// Whether the photo button shows on the Us tab's drawing tile. The person can take it off from
    /// this screen when it opened from that button, and the screen stays in the You tab.
    static let homeButtonHiddenKey = "paeonia.widgetPhoto.homeButtonHidden"

    @State var viewModel: WidgetPhotoViewModel
    let partnerName: String
    let partnerUserID: UUID?
    var onReportedAndLeft: () -> Void = {}
    /// Opened from the Us tab's button, so the toolbar offers to take that button off.
    var offersHidingHomeButton = false

    @AppStorage(Self.homeButtonHiddenKey) private var homeButtonHidden = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    @State private var pickerItem: PhotosPickerItem?
    @State private var isLibraryPresented = false
    @State private var isCameraPresented = false
    @State private var isRemoveConfirmationPresented = false
    @State private var reportTarget: PrivacyReportTarget?

    var body: some View {
        ScrollView {
            VStack(spacing: PaeoniaSpacing.space20) {
                if viewModel.photos != nil || viewModel.choice != nil {
                    mineSection
                    theirsSection
                } else if let failure = viewModel.loadFailure {
                    PaeoniaLoadFailureView(failure: failure, offlineMessage: .widgetPhotoLoadOffline) {
                        Button(String(localized: .commonTryAgain)) {
                            Task { await viewModel.refresh() }
                        }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                    }
                } else {
                    WidgetPhotoLoadingView()
                }
            }
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.screenTopSpacing)
            .paeoniaReadableWidth(560)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(.paeoniaBackgroundPrimary)
        .navigationTitle(Text(.widgetPhotoTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if offersHidingHomeButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button(action: hideHomeButton) {
                            Label(.widgetPhotoHideHomeButton, systemImage: "eye.slash")
                        }
                        .accessibilityIdentifier("widgetPhoto.hideHomeButton")
                    } label: {
                        Label(.settingsMoreLabel(String(localized: .widgetPhotoTitle)), systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                    }
                    .accessibilityIdentifier("widgetPhoto.options")
                }
            }
        }
        .task { await viewModel.run() }
        .task { await DeliveredNotifications.clear(types: ["widget_photo_updated"]) }
        .task(id: pickerItem) {
            guard let item = pickerItem else { return }
            await viewModel.choose { try? await item.loadTransferable(type: Data.self) }
            if pickerItem == item { pickerItem = nil }
        }
        .fullScreenCover(isPresented: $isCameraPresented) {
            DailyCameraPicker { data in
                Task { await viewModel.choose { data } }
            }
            .ignoresSafeArea()
        }
        .alert(Text(.widgetPhotoRemoveConfirmTitle(partnerName)), isPresented: $isRemoveConfirmationPresented) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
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

    private var actionLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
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
            mediaAssetID: mine.mediaAssetID, senderID: viewModel.ownerUserID,
            label: Text(.widgetPhotoMineAccessibility(partnerName)),
            sentImage: viewModel.sentImages[mine.mediaAssetID]
        ) { _ in
            actionLayout {
                pickMenu(title: .widgetPhotoChange)
                Button(String(localized: .widgetPhotoRemove)) { isRemoveConfirmationPresented = true }
                    .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: viewModel.activity == .removing))
                    .disabled(viewModel.isBusy)
                    .accessibilityIdentifier("widgetPhoto.remove")
            }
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
                actionLayout {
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
        WidgetPhotoAssetImage(
            mediaAssetID: theirs.mediaAssetID, senderID: partnerUserID,
            label: Text(.widgetPhotoTheirsAccessibility(theirs.senderName ?? partnerName))
        ) { image in
            actionLayout {
                Group {
                    if let image {
                        // Only the share sheet displays these images.
                        // swiftlint:disable accessibility_label_for_image
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(Text(.widgetPhotoTitle), image: Image(uiImage: image))
                        ) {
                        // swiftlint:enable accessibility_label_for_image
                            Text(.widgetPhotoSave)
                        }
                    } else {
                        Button(String(localized: .widgetPhotoSave)) {}
                            .disabled(true)
                    }
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                Button(String(localized: .widgetPhotoReport)) {
                    reportTarget = .mediaAsset(assetID: theirs.mediaAssetID, sentAt: theirs.sentAt)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .disabled(partnerUserID == nil)
            }
        }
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
}

private struct WidgetPhotoLoadingView: View {
    var body: some View {
        PaeoniaLoadingState {
            VStack(spacing: PaeoniaSpacing.space20) {
                ForEach(0..<2, id: \.self) { _ in
                    PaeoniaCard(padding: PaeoniaSpacing.space20, surface: .raised) {
                        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                            PaeoniaSkeletonLine(width: 160, height: PaeoniaSpacing.space16)
                            WidgetPhotoFrame(image: nil)
                                .frame(maxWidth: .infinity)
                            PaeoniaSkeletonLine(width: 240)
                        }
                    }
                }
            }
        }
    }
}
