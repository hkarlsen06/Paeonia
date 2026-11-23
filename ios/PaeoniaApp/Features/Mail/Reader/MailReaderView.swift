import SwiftUI

/// One letter. A letter that waits to be opened shows as a sealed envelope. Tapping it folds
/// the flap back, opens the letter on the server, and the letter rises out of the pocket.
struct MailReaderView: View {
    let mail: MailViewModel
    let people: MailPeople
    let letterID: UUID
    let onWriteBack: () -> Void
    let onEdit: () -> Void

    private static let envelopeWidth: CGFloat = 260

    @State private var opening = DailyPromptEnvelopeOpening.closed
    /// The envelope stays up while it opens, so the letter rises out of it before the page shows.
    @State private var isOpeningEnvelope = false
    @State private var reportTarget: PrivacyReportTarget?
    @State private var isConfirmingUnsend = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let letter = mail.letter(id: letterID) {
                ScrollView {
                    content(letter)
                        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                        .paeoniaReadableWidth(PaeoniaSpacing.readableContentWidth)
                }
                .toolbar {
                    if letter.recipientUserID == people.currentUserID, letter.state == .opened {
                        ToolbarItem(placement: .primaryAction) { reportMenu(letter) }
                    }
                }
            } else {
                PaeoniaEmptyStateView(title: .mailErrorLetterGone, systemImage: "envelope.open") {
                    Button {
                        dismiss()
                    } label: {
                        Text(.mailReaderBackToMailbox)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .accessibilityIdentifier("mail.reader.back")
                }
                .padding(PaeoniaSpacing.screenHorizontalPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paeoniaBackgroundPrimary)
        .navigationBarTitleDisplayMode(.inline)
        .alert(Text(.mailDeleteSealedTitle), isPresented: $isConfirmingUnsend) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                Task { await unsend() }
            } label: {
                Text(.mailDeleteSealedAction)
            }
        } message: {
            Text(.mailDeleteSealedMessage(people.partnerName))
        }
        .navigationDestination(item: $reportTarget) { target in
            if let partnerUserID = people.partnerUserID {
                ReportAndLeaveView(
                    partnerUserID: partnerUserID,
                    partnerName: people.partnerName,
                    reportTarget: target,
                    onReportedAndLeft: people.onReportedAndLeft
                )
            }
        }
    }

    @ViewBuilder
    private func content(_ letter: Letter) -> some View {
        if letter.body == nil || isOpeningEnvelope {
            sealed(letter)
                .containerRelativeFrame(.vertical, alignment: .center)
        } else {
            VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                MailLetterPage(letter: letter, people: people)
                if letter.recipientUserID == people.currentUserID {
                    Button(action: onWriteBack) {
                        Text(.mailReaderWriteBack)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .accessibilityIdentifier("mail.reader.writeBack")
                } else if letter.state == .sealed {
                    sealedActions(letter)
                }
            }
            .padding(.vertical, PaeoniaSpacing.screenTopSpacing)
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func sealedActions(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                if mail.change(letter) { onEdit() }
            } label: {
                Text(.mailChangeTitle)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("mail.reader.change")
            Button(role: .destructive) {
                isConfirmingUnsend = true
            } label: {
                Text(.mailDeleteSealedAction)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("mail.reader.unsend")
        }
    }

    private func unsend() async {
        guard let letter = mail.letter(id: letterID), await mail.delete(letter) else { return }
        dismiss()
    }

    private func reportMenu(_ letter: Letter) -> some View {
        Menu {
            Button(role: .destructive) {
                reportTarget = .letter(letterID: letter.id)
            } label: {
                Label {
                    Text(.mailReaderReport)
                } icon: {
                    Image(systemName: "exclamationmark.bubble")
                }
            }
        } label: {
            Label {
                Text(.mailReaderMore)
            } icon: {
                Image(systemName: "ellipsis")
            }
        }
    }

    /// The envelope sits in the middle of the screen with the name just above it. A hidden copy
    /// of the name below keeps it there. The open flap folds back over the name, so the name
    /// fades as the flap starts to move, and the letter page shows it again.
    private func sealed(_ letter: Letter) -> some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            sealedTitle
                .opacity(opening == .closed ? 1 : 0)
            Button {
                Task { await open(letter) }
            } label: {
                envelope
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(mail.openingLetterID != nil)
            .accessibilityLabel(Text(.mailReaderOpenAction))
            .accessibilityIdentifier("mail.reader.envelope")
            sealedTitle
                .hidden()
        }
    }

    private var sealedTitle: some View {
        Text(.mailReaderFrom(people.partnerName))
            .font(PaeoniaTypography.title)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
    }

    /// The seal comes off as the flap starts to fold back.
    private var envelope: some View {
        DailyPromptEnvelope(width: Self.envelopeWidth, opening: opening)
            .overlay(alignment: .topLeading) {
                Image(.homeWaxSealPink)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: Self.envelopeWidth * 0.27)
                    .position(Self.sealCenter)
                    .scaleEffect(opening == .closed ? 1 : 1.3)
                    .opacity(opening == .closed ? 1 : 0)
            }
            .modifier(MailEnvelopeTapHint(
                isActive: opening == .closed && mail.openingLetterID == nil,
                target: Self.sealCenter
            ))
    }

    private static let sealCenter = CGPoint(
        x: envelopeWidth * 0.495,
        y: envelopeWidth / PaeoniaEnvelopeLayer.aspect * 0.614
    )

    private func open(_ letter: Letter) async {
        isOpeningEnvelope = true
        withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 0.45)) { opening = .flapOpening }
        let opened = await mail.open(letter)
        guard opened != nil else {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 0.3)) { opening = .closed }
            isOpeningEnvelope = false
            return
        }
        PaeoniaHaptics.giftUnwrapped()
        withAnimation(reduceMotion ? nil : .spring(duration: 0.5)) { opening = .letterOut }
        if !reduceMotion { try? await Task.sleep(for: .milliseconds(700)) }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningEnvelope = false }
    }
}

/// The letter itself: its card, who it is from or to, the note and the photo.
struct MailLetterPage: View {
    let letter: Letter
    let people: MailPeople

    @ScaledMetric(relativeTo: .title) private var artWidth: CGFloat = 96
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            header
            if let body = letter.body {
                Text(verbatim: body)
                    .font(.system(.title3, design: .serif))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("mail.reader.body")
            }
            if let mediaAssetID = letter.mediaAssetID {
                MailLetterPhoto(mediaAssetID: mediaAssetID)
            }
            if isOwn, let status = sentStatus {
                Text(verbatim: status)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .background(
            RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                .fill(Color.paeoniaBackgroundSecondary)
        )
    }

    /// Side by side, or stacked at the accessibility text sizes so the name keeps its width.
    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: PaeoniaSpacing.space16))
        return layout {
            if let templateKey = letter.templateKey {
                Image(LetterTemplate(templateKey).art)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: min(artWidth, 160), height: min(artWidth, 160))
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(isOwn ? .mailReaderTo(people.partnerName) : .mailReaderFrom(people.partnerName))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                if let createdAt = letter.createdAt {
                    Text(.mailReaderWritten(createdAt.formatted(date: .long, time: .shortened)))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
    }

    private var isOwn: Bool {
        letter.authorUserID == people.currentUserID
    }

    private var sentStatus: String? {
        switch letter.state {
        case .sealed:
            letter.deliverAt.map { date in
                let when = date.formatted(.dateTime.weekday(.wide).day().month().hour().minute())
                return String(localized: .mailStatusArrives(when))
            } ?? String(localized: .mailStatusWaitsForMeeting)
        case .delivered:
            String(localized: .mailStatusDelivered)
        case .opened:
            String(localized: .mailStatusOpened(people.partnerName))
        }
    }
}

/// Where a letter's photo is kept on this phone. It goes through the memory photo download
/// cache, since it is stored the same way, and the decoded image is kept at `maxPixelSize`.
nonisolated enum MailLetterPhotoCache {
    static let maxPixelSize = 2_048

    /// Removes the photos of letters that left this phone's lists.
    static func evict(_ mediaAssetIDs: [UUID]) async {
        await MemoryMediaImageService.shared?.evict(mediaAssetIDs: mediaAssetIDs)
        for mediaAssetID in mediaAssetIDs {
            MemoryImageDecoding.remove(mediaAssetID, maxPixelSize: maxPixelSize)
        }
    }
}

/// The photo in a letter. A tap opens it full screen, and a failed photo retries on tap.
struct MailLetterPhoto: View {
    let mediaAssetID: UUID
    @State private var load = ImageLoad<UUID>.loading
    @State private var viewerSelection: PaeoniaImageViewerSelection?

    private static let maxPixelSize = MailLetterPhotoCache.maxPixelSize

    var body: some View {
        ZStack {
            if let image = load.image(for: mediaAssetID) {
                Button {
                    showFullScreen(image)
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(.mailReaderPhoto))
                .accessibilityIdentifier("mail.reader.photo")
            } else if load.hasFailed(for: mediaAssetID) {
                Button {
                    Task { await loadPhoto() }
                } label: {
                    Label {
                        Text(.storiesViewerPhotoFailed)
                    } icon: {
                        Image(systemName: "photo")
                    }
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous))
        .task(id: mediaAssetID) { await loadPhoto() }
        .paeoniaImageViewer(selection: $viewerSelection)
    }

    /// The viewer loads the full photo itself, since `image` is decoded smaller and looks soft when zoomed.
    private func showFullScreen(_ image: UIImage) {
        let mediaAssetID = mediaAssetID
        let description = String(localized: .mailReaderPhoto)
        let item = if let provider = MemoryMediaImageProviderFactory.shared {
            PaeoniaImageViewerItem(id: mediaAssetID, accessibilityText: description) {
                guard let data = await provider.imageData(for: mediaAssetID) else { return nil }
                return await MemoryImageDecoding.downsample(
                    data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                )
            }
        } else {
            PaeoniaImageViewerItem(id: mediaAssetID, image: image, accessibilityText: description)
        }
        viewerSelection = PaeoniaImageViewerSelection(items: [item], initialItemID: mediaAssetID.uuidString)
    }

    private func loadPhoto() async {
        if load.image(for: mediaAssetID) != nil { return }
        if let cached = MemoryImageDecoding.cachedImage(for: mediaAssetID, maxPixelSize: Self.maxPixelSize) {
            load = .loaded(mediaAssetID, cached)
            return
        }
        load = .loading
        let generation = MemoryImageDecoding.generation
        var decoded: UIImage?
        if let data = await MemoryMediaImageProviderFactory.shared?.imageData(for: mediaAssetID) {
            decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: Self.maxPixelSize)
        }
        guard !Task.isCancelled else { return }
        if let decoded {
            MemoryImageDecoding.store(
                decoded, for: mediaAssetID, maxPixelSize: Self.maxPixelSize, generation: generation
            )
        }
        withAnimation(PaeoniaMotion.stateChange) {
            load = ImageLoad(decoded, for: mediaAssetID)
        }
    }
}
