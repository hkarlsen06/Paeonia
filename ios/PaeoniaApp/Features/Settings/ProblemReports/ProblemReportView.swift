import PhotosUI
import SwiftUI

/// Report a problem, pushed from the You tab. One field and Send, with optional screenshots, and
/// below them the reports this person sent with the developer's status and reply.
struct ProblemReportView: View {
    @Bindable var viewModel: ProblemReportViewModel

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var isLoadingHistory = false
    @State private var historyLimit = PaeoniaPageLimit()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isMessageFocused: Bool

    var body: some View {
        PaeoniaReadableScroll(alignment: .leading) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.sectionSpacing) {
                composer
                ProblemReportHistory(
                    reports: viewModel.reports.map { Array($0.prefix(historyLimit.count)) },
                    loadFailure: viewModel.loadFailure,
                    newReplyIDs: viewModel.newReplyIDs,
                    isLoading: isLoadingHistory
                ) {
                    Task { await loadHistory() }
                }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: viewModel.reports)
            .padding(.top, PaeoniaSpacing.screenTopSpacing)
            .padding(.bottom, PaeoniaSpacing.space24)
        }
        .onScrollNearEnd(showMore: $historyLimit, of: viewModel.reports?.count ?? 0)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneBar(isFocused: isMessageFocused)
        .paeoniaScreenBackground()
        .paeoniaBottomBar {
            sendButton
        }
        .navigationTitle(Text(.problemReportTitle))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: viewModel.reportID) {
            await viewModel.prepareDiagnostics {
                await ProblemReportDiagnostics.current(dynamicTypeSize: dynamicTypeSize, colorScheme: colorScheme)
            }
        }
        .task {
            await loadHistory()
        }
        // A reply that arrives while the screen is open raises the badge, so read again. Reading marks it
        // as seen, so behind the App Lock's cover it waits for the unlock.
        .onChange(of: AppLockModel.shared.isCovering ? 0 : AppBadges.shared.counts.more) { _, count in
            if count > 0 { Task { await viewModel.load() } }
        }
        .onChange(of: pickerItems) { _, items in
            addPicked(items)
        }
        .onDisappear { viewModel.leave() }
        // Also what happened to a send that finished while the screen was closed.
        .onChange(of: viewModel.event, initial: true) { _, event in
            guard let event else { return }
            bannerCenter.show(banner(for: event))
            viewModel.consumeEvent()
        }
    }

    private func loadHistory() async {
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        await viewModel.load()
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
                focusesOnAppear: AppBadges.shared.counts.more == 0,
                isFocused: $isMessageFocused
            )
            .paeoniaMarginOffset()
            .disabled(viewModel.isSending)
            .accessibilityIdentifier("problemReport.message")

            disclosure

            ProblemReportScreenshotStrip(
                screenshots: viewModel.screenshots,
                previews: viewModel.previews,
                isPreparing: viewModel.isPreparingScreenshots,
                onRemove: viewModel.removeScreenshot
            )
            .paeoniaMarginOffset()
            .disabled(viewModel.isSending)

            if viewModel.screenshotsLeft > 0 {
                screenshotPicker
            }
            ProblemReportDetails(diagnostics: viewModel.diagnostics)
        }
    }

    private var disclosure: some View {
        Text(.problemReportDiagnosticsNote)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("problemReport.disclosure")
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
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(.rect)
        }
        .tint(.paeoniaAccentPrimary)
        .disabled(viewModel.isSending || viewModel.isPreparingScreenshots)
        .accessibilityIdentifier("problemReport.addScreenshots")
    }

    private var sendButton: some View {
        Button {
            Task { await viewModel.send() }
        } label: {
            Text(.problemReportSend)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isSending))
        .paeoniaMarginOffset()
        .disabled(!viewModel.canSend)
        .accessibilityLabel(Text(viewModel.isSending ? .problemReportSending : .problemReportSend))
        .accessibilityIdentifier("problemReport.send")
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space12)
        .paeoniaReadableWidth()
        .onboardingBottomBarFade()
    }

    private func addPicked(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        pickerItems = []
        Task {
            await viewModel.addScreenshots(items) { item in
                try? await item.loadTransferable(type: Data.self)
            }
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
                message: String(localized: failure == .offline ? .commonOfflineMessage : .commonActionFailedMessage),
                timing: failure == .offline ? .offlineThen(String(localized: .commonActionFailedMessage)) : .standard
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
                            .tint(.paeoniaAccentPrimary)
                            .frame(width: Self.side, height: Self.side)
                            .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.inside))
                            .accessibilityLabel(Text(.commonLoading))
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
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
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.inside, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text(.problemReportScreenshotLabel(number)))

            removeButton(for: screenshot.id, number: number)
        }
    }

    private func removeButton(for id: UUID, number: Int) -> some View {
        Button {
            onRemove(id)
        } label: {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.paeoniaShade(.dense))
                .font(.title3)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(PaeoniaSpacing.space4)
                .frame(
                    width: PaeoniaSpacing.compactButtonHeight,
                    height: PaeoniaSpacing.compactButtonHeight,
                    alignment: .topTrailing
                )
                .contentShape(.rect)
                .accessibilityHidden(true)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.problemReportScreenshotRemove(number)))
    }
}
