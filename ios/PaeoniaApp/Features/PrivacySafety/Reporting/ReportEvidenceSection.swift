import ImageIO
import SwiftUI
import UIKit

/// The parts of the reported content the reporter can share, each shown in full with its own
/// switch. Every switch starts off, and what is on is exactly what the report sends.
struct ReportEvidenceSection: View {
    let partnerName: String
    let target: PrivacyReportTarget
    let state: ReportAndLeaveViewModel.EvidenceState
    @Binding var selection: Set<String>
    let onRetry: () -> Void

    var body: some View {
        PaeoniaCard(surface: .raised) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(.reportEvidenceTitle)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(.reportEvidenceDescription)
                    Text(.reportEvidenceKept(partnerName))
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .loading:
            HStack(spacing: PaeoniaSpacing.space8) {
                ProgressView()
                Text(.reportEvidenceLoading)
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
        case .failed:
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                Text(.reportEvidenceFailed)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: onRetry) { Text(.commonTryAgain) }
                    .accessibilityIdentifier("report.evidence.retry")
            }
        case let .loaded(evidence):
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                ForEach(evidence.items) { item in
                    Divider()
                        .overlay(.paeoniaBorder)
                    ReportEvidenceRow(item: item, target: target, isOn: isOn(item.id))
                }
                if evidence.unavailableCount > 0 {
                    note(.reportEvidenceUnavailable)
                } else if evidence.items.isEmpty {
                    note(.reportEvidenceEmpty)
                }
            }
        }
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func isOn(_ id: String) -> Binding<Bool> {
        Binding {
            selection.contains(id)
        } set: { isOn in
            if isOn {
                selection.insert(id)
            } else {
                selection.remove(id)
            }
        }
    }
}

private struct ReportEvidenceRow: View {
    let item: ReportEvidenceItem
    let target: PrivacyReportTarget
    @Binding var isOn: Bool
    @State private var viewer: PaeoniaImageViewerSelection?
    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Toggle(isOn: $isOn) { Text(title) }
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .tint(.paeoniaDestructive)
                .accessibilityIdentifier("report.evidence.\(item.id)")
            // Inspecting the file must never turn on sharing.
            preview
        }
        .paeoniaImageViewer(selection: $viewer)
    }

    private var title: LocalizedStringResource {
        switch item.content {
        case let .text(field, _):
            switch field {
            case "option": .reportEvidenceItemChoice
            case "text": .reportEvidenceItemAnswer
            default:
                if case .letter = target { .reportEvidenceItemLetter } else { .reportEvidenceItemMessage }
            }
        case let .file(file):
            switch file.kind {
            case .photo: .reportEvidenceItemPhoto
            case .video: .reportEvidenceItemVideo
            case .voice: .reportEvidenceItemVoice
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        switch item.content {
        case let .text(_, text):
            Text(verbatim: text)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case let .file(file):
            if let movie = file.movie {
                Button {
                    show(PaeoniaImageViewerItem(id: item.id, videoFile: { PaeoniaVideoFile(url: movie.url) }))
                } label: {
                    Label { Text(.videoViewerPlay) } icon: { Image(systemName: "play.circle") }
                        .frame(minHeight: 44)
                }
            } else if file.kind == .voice, let bytes = file.data {
                DailyVoicePlaybackView(source: .data(bytes))
            } else if let data = file.data {
                photo(file, data: data)
            }
            Text(Int64(file.byteCount).formatted(.byteCount(style: .file)))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    private func photo(_ file: ReportEvidenceItem.File, data: Data) -> some View {
        Button {
            if file.mimeType == "image/gif" {
                show(PaeoniaImageViewerItem(id: item.id, animatedDataLoader: { data }))
            } else {
                show(PaeoniaImageViewerItem(id: item.id, image: thumbnail, imageLoader: { UIImage(data: data) }))
            }
        } label: {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 220, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            } else {
                Text(.reportEvidenceItemPhoto)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.reportEvidenceItemPhoto))
        .task(id: file.sha256) {
            thumbnail = await Self.downsample(data)
        }
    }

    private func show(_ page: PaeoniaImageViewerItem) {
        viewer = PaeoniaImageViewerSelection(items: [page], initialItemID: page.id)
    }

    @concurrent
    private nonisolated static func downsample(_ data: Data) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 660
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
