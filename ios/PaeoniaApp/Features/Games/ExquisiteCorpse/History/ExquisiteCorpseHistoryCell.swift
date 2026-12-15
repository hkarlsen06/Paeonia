import SwiftUI

struct ExquisiteCorpseHistoryCell: View {
    let figure: RemoteExquisiteCorpseFigure
    let partnerName: String
    let isStarred: Bool
    let drawings: GameHistoryDrawings

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            picture
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                if let name = figure.name {
                    Text(verbatim: name)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextPrimary)
                } else {
                    Text(.exquisiteCorpseRevealNumber(figure.number))
                        .monospacedDigit()
                }
                Text(shortDate)
                    .monospacedDigit()
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PaeoniaSpacing.space4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var shortDate: String {
        (figure.finishedAt ?? figure.createdAt).formatted(.dateTime.day().month(.abbreviated))
    }

    private var accessibilityText: Text {
        switch (figure.name, isStarred) {
        case let (name?, true): Text(.exquisiteCorpseHistoryCellNamedStarredA11Y(name, figure.number, partnerName))
        case let (name?, false): Text(.exquisiteCorpseHistoryCellNamedA11Y(name, figure.number, partnerName))
        case (nil, true): Text(.exquisiteCorpseHistoryCellStarredA11Y(figure.number, partnerName))
        case (nil, false): Text(.exquisiteCorpseHistoryCellA11Y(figure.number, partnerName))
        }
    }

    private var picture: some View {
        VStack(spacing: 0) {
            ForEach(ExquisiteCorpsePartKind.allCases, id: \.self) { kind in
                let item = figure.part(at: kind.rawValue).flatMap { part in
                    part.drawingMediaAssetID.map {
                        GameDrawingReference(
                            assetID: $0, use: .corpseDrawing(partID: part.id, drawerID: part.drawerUserID)
                        )
                    }
                }
                GameHistoryThumbnail(item: item, drawings: drawings)
            }
        }
        .overlay { folds }
        .overlay(alignment: .topTrailing) {
            if isStarred {
                Image(systemName: "star.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.paeoniaCelebration)
                    .padding(PaeoniaSpacing.space4)
                    .frame(minWidth: 24, minHeight: 24)
                    .background(.paeoniaBackgroundSecondary.paeoniaShade(.dense), in: Circle())
                    .padding(PaeoniaSpacing.space8)
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            StoredReactionBadge(target: .exquisiteCorpseFigure(figure.id))
                .padding(PaeoniaSpacing.space8)
        }
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        .animation(PaeoniaMotion.stateChange, value: isStarred)
    }

    /// A hairline at each fold, so the parts stay readable.
    private var folds: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            ForEach(ExquisiteCorpsePartKind.allCases.dropFirst(), id: \.self) { _ in
                hairline
                Spacer(minLength: 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var hairline: some View {
        Rectangle()
            .fill(.paeoniaTextTertiary.paeoniaShade(.soft))
            .frame(height: PaeoniaRadius.strokeHairline)
    }
}
