import SwiftUI

/// The "Download my data" card: ask for a copy, watch it get built, and download
/// it. It owns its banners, so a screen or a sheet can host it. A host with its
/// own presentation context mounts `paeoniaBanner` itself.
struct DataExportSection: View {
    @Bindable var viewModel: DataExportViewModel
    var showsTitle = true
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            content
        }
        .padding(PaeoniaSpacing.space16)
        .task {
            await viewModel.load()
        }
        .task {
            await viewModel.observe()
        }
        .task(id: viewModel.phase) {
            if case .ready = viewModel.phase {
                await DeliveredNotifications.clear(types: ["data_export_ready"])
            }
        }
        .onChange(of: viewModel.loadFailure) { _, failure in
            if failure == nil { bannerCenter.dismiss(for: .dataExportLoad) }
        }
        .onChange(of: viewModel.export?.id) { _, id in
            if id != nil { bannerCenter.dismiss(for: .dataExportRequest) }
            bannerCenter.dismiss(for: .dataExportDelete)
            bannerCenter.dismiss(for: .dataExportDownload)
        }
        .onChange(of: viewModel.isConfirmingSave) { _, isReady in
            if isReady { bannerCenter.dismiss(for: .dataExportDownload) }
        }
        .onChange(of: viewModel.notice) { _, notice in
            guard let notice else {
                return
            }
            showBanner(for: notice)
            viewModel.dismissNotice()
        }
        .onDisappear { viewModel.finishedSharing() }
        .alert(Text(.privacySafetyDataExportSaveTitle), isPresented: $viewModel.isConfirmingSave) {
            Button {
                viewModel.confirmSave()
            } label: {
                Text(viewModel.hasUnavailableItems
                    ? .privacySafetyDataExportSaveAvailable : .privacySafetyDataExportSaveChoose)
            }
            Button(role: .cancel) { viewModel.finishedSharing() } label: { Text(.commonCancel) }
        } message: {
            Text(saveWarning)
        }
        .sheet(
            isPresented: Binding(
                get: { viewModel.filesToShare != nil },
                set: { isPresented in
                    if !isPresented {
                        viewModel.finishedSharing()
                    }
                }
            )
        ) {
            DataExportShareSheet(files: viewModel.filesToShare ?? []) {
                viewModel.finishedSharing()
            }
            .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            .presentationBackground(.paeoniaBackgroundPrimary)
        }
    }

    private var saveWarning: LocalizedStringResource {
        guard viewModel.hasUnavailableItems else { return .privacySafetyDataExportSaveMessage }
        return viewModel.needsRecovery ? .privacySafetyDataExportSaveIncomplete : .privacySafetyDataExportSaveOlder
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .loading:
            header(initialTitle, message: .privacySafetyDataExportDescription)
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(Text(.privacySafetyLoading))
        case let .unavailable(failure):
            PaeoniaLoadFailureView(failure: failure, offlineMessage: .privacySafetyDataExportOfflineMessage) {
                Button {
                    Task { await viewModel.load() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier("dataExport.retryStatus")
            }
        case .notRequested:
            askContent(message: .privacySafetyDataExportDescription, button: .privacySafetyDataExportPrepare)
        case .sending:
            askContent(
                message: .privacySafetyDataExportDescription,
                button: .privacySafetyDataExportPrepare,
                isSending: true
            )
        case let .preparing(progress):
            preparingContent(progress: progress)
        case let .ready(export):
            readyContent(export)
        case let .downloading(_, progress):
            downloadingContent(progress)
        case .failed:
            failedContent
        case .expired:
            askContent(
                title: .privacySafetyDataExportExpiredTitle,
                message: .privacySafetyDataExportExpiredMessage,
                button: .privacySafetyDataExportPrepareAgain
            )
        }
    }

    // MARK: - States

    private func askContent(
        title: LocalizedStringResource? = nil,
        message: LocalizedStringResource,
        button: LocalizedStringResource,
        isSending: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            header(title ?? initialTitle, message: message)

            Toggle(isOn: $viewModel.includesFiles) {
                Text(.privacySafetyDataExportIncludeFilesTitle)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.privacySafetyDataExportIncludeFilesDescription)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .disabled(isSending)

            Button {
                Task { await viewModel.prepare() }
            } label: {
                Text(button)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isSending))
            .disabled(isSending)
        }
    }

    private func preparingContent(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            header(.privacySafetyDataExportPreparingTitle, message: .privacySafetyDataExportPreparingMessage)
            progressBar(progress, label: .privacySafetyDataExportPreparingTitle)
        }
    }

    private func readyContent(_ export: DataExport) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            readyDetails(export)

            Button {
                viewModel.download()
            } label: {
                Text(.privacySafetyDataExportDownload)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())

            Button {
                Task { await viewModel.deleteCopy() }
            } label: {
                Text(.privacySafetyDataExportDelete)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            PaeoniaSupportLink()
                .frame(maxWidth: .infinity)
        }
    }

    private func readyDetails(_ export: DataExport) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Label {
                Text(.privacySafetyDataExportReadyTitle)
            } icon: {
                Image(systemName: "checkmark.circle")
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaSuccess)
            .accessibilityAddTraits(.isHeader)

            if let expiresAt = export.expiresAt {
                let date = expiresAt.formatted(date: .abbreviated, time: .shortened)
                detail(.privacySafetyDataExportReadyExpires(date))
            }
            detail(.privacySafetyDataExportReadySize(export.byteSize.formatted(.byteCount(style: .file))))
            if export.partCount > 1 {
                detail(.privacySafetyDataExportReadyParts(Int32(export.partCount)))
            }
            if export.skippedFileCount > 0 {
                detail(.privacySafetyDataExportReadySkipped(Int32(export.skippedFileCount)))
            }
        }
    }

    private func downloadingContent(_ progress: DataExportDownloadProgress) -> some View {
        let title: LocalizedStringResource = progress.partCount > 1
            ? .privacySafetyDataExportDownloadingPart(Int32(progress.part), Int32(progress.partCount))
            : .privacySafetyDataExportDownloading
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(title)
                .font(PaeoniaTypography.bodyEmphasis)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextPrimary)

            progressBar(progress.fraction, label: .privacySafetyDataExportDownloading)

            Button { viewModel.finishedSharing() } label: { Text(.commonCancel) }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            header(.privacySafetyDataExportFailedTitle, message: .privacySafetyDataExportFailedMessage)

            Button {
                Task { await viewModel.prepare() }
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            PaeoniaSupportLink()
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Pieces

    private var initialTitle: LocalizedStringResource? {
        showsTitle ? .privacySafetyDataExportTitle : nil
    }

    private func header(_ title: LocalizedStringResource?, message: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            if let title {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
            }

            detail(message)
        }
    }

    private func detail(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func progressBar(_ fraction: Double, label: LocalizedStringResource) -> some View {
        let progress = min(max(fraction, 0), 1)
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            ProgressView(value: progress)
                .tint(.paeoniaAccentPrimary)
                .accessibilityLabel(Text(label))
                .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))

            Text(progress, format: .percent.precision(.fractionLength(0)))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .monospacedDigit()
                .accessibilityHidden(true)
        }
    }

}

// MARK: - Banners

extension DataExportSection {
    private func showBanner(for notice: DataExportViewModel.Notice) {
        switch notice {
        case .limitReached:
            bannerCenter.show(
                .info(
                    title: String(localized: .privacySafetyDataExportLimitTitle),
                    message: String(localized: .privacySafetyDataExportLimitMessage),
                    systemImage: "clock.fill"
                )
            )
        case .notAvailable:
            bannerCenter.show(
                .info(
                    title: String(localized: .privacySafetyDataExportExpiredTitle),
                    message: String(localized: .privacySafetyDataExportExpiredMessage),
                    systemImage: "hourglass"
                )
            )
        case let .loadFailed(failure):
            guard viewModel.loadFailure != nil else { return }
            showError(.privacySafetyDataExportLoadFailedTitle, failure: failure, for: .dataExportLoad)
        case let .requestFailed(failure):
            showError(.privacySafetyDataExportRequestFailedTitle, failure: failure, for: .dataExportRequest)
        case let .downloadFailed(failure):
            showError(.privacySafetyDataExportDownloadFailedTitle, failure: failure, for: .dataExportDownload)
        case .diskFull, .integrity:
            let message: LocalizedStringResource = notice == .diskFull
                ? .privacySafetyDataExportDiskFull : .privacySafetyDataExportIntegrity
            bannerCenter.show(.error(
                title: String(localized: .privacySafetyDataExportDownloadFailedTitle),
                message: String(localized: message)
            ), for: .dataExportDownload)
        case let .deleteFailed(failure):
            showError(.privacySafetyDataExportDeleteFailedTitle, failure: failure, for: .dataExportDelete)
        }
    }

    /// Only a phone without a connection is told to check it.
    private func showError(
        _ title: LocalizedStringResource, failure: PaeoniaFailure, for source: PaeoniaBannerSource
    ) {
        let message: LocalizedStringResource = switch failure {
        case .offline:
            .privacySafetyDataExportOfflineMessage
        case .other:
            .commonActionFailedMessage
        }
        bannerCenter.show(
            .error(title: String(localized: title), message: String(localized: message), timing: .forFailure(failure)),
            for: source
        )
    }
}

/// The iOS share sheet for the downloaded zip files, where the person picks
/// Save to Files, AirDrop or another app.
struct DataExportShareSheet: UIViewControllerRepresentable {
    let files: [URL]
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: files, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            onFinish()
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
