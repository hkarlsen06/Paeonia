import PhotosUI
import SwiftUI

/// Report a problem, pushed from More. One field and Send, with optional screenshots, and
/// below them the reports this person sent with the developer's status and reply.
struct ProblemReportView: View {
    @Bindable var viewModel: ProblemReportViewModel

    @State private var pickerItems: [PhotosPickerItem] = []
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                composer
                ProblemReportHistory(
                    reports: viewModel.reports,
                    loadFailure: viewModel.loadFailure,
                    newReplyIDs: viewModel.newReplyIDs
                )
            }
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .paeoniaScreenBackground()
        .paeoniaBottomBar {
            sendButton
        }
        .navigationTitle(Text(.problemReportTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.load()
        }
        // A reply that arrives while the screen is open raises the badge, so read again.
        .onChange(of: AppBadges.shared.counts.more) { _, count in
            if count > 0 { Task { await viewModel.load() } }
        }
        .onChange(of: pickerItems) { _, items in
            addPicked(items)
        }
        .onChange(of: viewModel.event) { _, event in
            guard let event else { return }
            bannerCenter.show(banner(for: event))
            viewModel.consumeEvent()
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.problemReportFieldLabel)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityHidden(true)

            PrivacySafetyMultilineField(
                text: $viewModel.draft,
                label: .problemReportFieldLabel,
                placeholder: .problemReportFieldPlaceholder,
                lineLimit: 5...12,
                characterLimit: ProblemReportViewModel.maxMessageLength,
                // Someone who came to read a reply gets no keyboard over it.
                focusesOnAppear: AppBadges.shared.counts.more == 0
            )
            .disabled(viewModel.isSending)
            .accessibilityIdentifier("problemReport.message")

            ProblemReportScreenshotStrip(
                screenshots: viewModel.screenshots,
                previews: viewModel.previews,
                isPreparing: viewModel.isPreparingScreenshots,
                onRemove: viewModel.removeScreenshot
            )

            if viewModel.screenshotsLeft > 0 {
                screenshotPicker
            }

            Text(.problemReportDiagnosticsNote)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var screenshotPicker: some View {
        PhotosPicker(
            selection: $pickerItems,
            maxSelectionCount: viewModel.screenshotsLeft,
            matching: .images,
            photoLibrary: .shared()
        ) {
            Label {
                Text(.problemReportScreenshotsAdd)
            } icon: {
                Image(systemName: "photo.badge.plus")
            }
            .font(PaeoniaTypography.bodyEmphasis)
        }
        .tint(.paeoniaAccentPrimary)
        .disabled(viewModel.isSending)
        .accessibilityIdentifier("problemReport.addScreenshots")
    }

    private var sendButton: some View {
        Button {
            Task {
                let diagnostics = await ProblemReportDiagnostics.current(
                    dynamicTypeSize: dynamicTypeSize,
                    colorScheme: colorScheme
                )
                await viewModel.send(diagnostics: diagnostics)
            }
        } label: {
            Text(viewModel.isSending ? .problemReportSending : .problemReportSend)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .disabled(!viewModel.canSend)
        .accessibilityIdentifier("problemReport.send")
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.vertical, PaeoniaSpacing.space12)
        .background(.paeoniaBackgroundPrimary)
    }

    private func addPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        Task {
            var files: [Data] = []
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self) { files.append(data) }
            }
            await viewModel.addScreenshots(files)
        }
    }

    private func banner(for event: ProblemReportViewModel.Event) -> PaeoniaBannerContent {
        switch event {
        case .sent:
            .info(
                title: String(localized: .problemReportSentTitle),
                message: String(localized: .problemReportSentMessage),
                systemImage: "checkmark.circle.fill"
            )
        case let .sendFailed(failure):
            .error(
                title: String(localized: .problemReportSendFailedTitle),
                message: String(localized: failure == .offline ? .commonOfflineMessage : .commonActionFailedMessage)
            )
        case .screenshotUnreadable:
            .error(message: String(localized: .problemReportScreenshotUnreadable))
        }
    }
}

/// The picked screenshots, each with a button that takes it off the report.
private struct ProblemReportScreenshotStrip: View {
    let screenshots: [ProblemReportScreenshot]
    let previews: [UUID: UIImage]
    let isPreparing: Bool
    let onRemove: (UUID) -> Void

    private static let side: CGFloat = 76

    var body: some View {
        if !screenshots.isEmpty || isPreparing {
            ScrollView(.horizontal) {
                HStack(spacing: PaeoniaSpacing.space8) {
                    ForEach(Array(screenshots.enumerated()), id: \.element.id) { index, screenshot in
                        thumbnail(screenshot, number: index + 1)
                    }
                    if isPreparing {
                        ProgressView()
                            .frame(width: Self.side, height: Self.side)
                    }
                }
                .padding(.top, PaeoniaSpacing.space8)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func thumbnail(_ screenshot: ProblemReportScreenshot, number: Int) -> some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image = previews[screenshot.id] {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.paeoniaBackgroundSecondary
                }
            }
            .frame(width: Self.side, height: Self.side)
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text(.problemReportScreenshotLabel(number)))

            Button {
                onRemove(screenshot.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .font(.title3)
            }
            .buttonStyle(.plain)
            .offset(x: 6, y: -6)
            .accessibilityLabel(Text(.problemReportScreenshotRemove(number)))
        }
    }
}
