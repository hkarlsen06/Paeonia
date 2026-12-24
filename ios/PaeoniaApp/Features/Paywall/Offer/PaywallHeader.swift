import SwiftUI
import UIKit

struct PaywallHeader: View {
    enum Drawing: Equatable {
        case none
        case loading
        case loaded(UIImage)
    }

    let audience: PaywallAudience
    let drawing: Drawing
    /// The arrival is on its way to the mark or the drawing here.
    let hidesArt: Bool
    let isEntranceReady: Bool

    /// How far the pink sheet the arrival left over the drawing has opened.
    @State private var opening = 1.0
    @Environment(\.compactPaywall) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let drawingSides: ClosedRange<CGFloat> = 56...220

    private var markWidth: CGFloat { compact ? 56 : 72 }

    var body: some View {
        VStack(spacing: compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space20) {
            if drawing == .none {
                markSlot
            } else {
                drawingSlot
            }

            text
                .screenEntrance(order: 1, isReady: isEntranceReady)
        }
    }

    private var markSlot: some View {
        PaeoniaMarkView()
            .animation(nil) { $0.opacity(hidesArt ? 0 : 1) }
            .screenEntrance(order: 0, isReady: isEntranceReady || hidesArt)
            .frame(
                width: markWidth,
                height: markWidth * PaeoniaMarkPaths.bounds.height / PaeoniaMarkPaths.bounds.width
            )
            .anchorPreference(key: PaywallHeaderSlot.self, value: .bounds) { .mark($0) }
    }

    /// The person's first drawing. The arrival's mark unfolds over it into a pink sheet, which
    /// then opens.
    private var drawingSlot: some View {
        drawingSquare
            .overlay { PaywallDrawingCover(opening: opening) }
            .animation(nil) { $0.opacity(hidesArt ? 0 : 1) }
            .screenEntrance(order: 0, isReady: isEntranceReady || hidesArt)
            .anchorPreference(key: PaywallHeaderSlot.self, value: .bounds) { .canvas($0) }
            .onChange(of: hidesArt, initial: true) { _, isHidden in
                if isHidden {
                    opening = 0
                } else if opening < 1 {
                    withAnimation(
                        reduceMotion ? nil : PaeoniaMotion.easeOut(duration: PaywallArrivalScore.drawingShows)
                    ) {
                        opening = 1
                    }
                }
            }
    }

    private var drawingSquare: some View {
        ZStack {
            if drawing == .loading {
                PaeoniaLoadingState {
                    DrawingCanvasShape().fill(.paeoniaSurfaceSecondary)
                }
                .transition(.opacity)
            } else if case let .loaded(image) = drawing {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .background(.paeoniaBackgroundPrimary)
                    .clipShape(DrawingCanvasShape())
                    .overlay {
                        DrawingCanvasShape()
                            .stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                    }
                    .accessibilityLabel(Text(.paywallHeaderDrawing))
                    .accessibilityIdentifier("paywall.header.drawing")
                    .transition(.opacity)
            }
        }
        .frame(
            minWidth: Self.drawingSides.lowerBound, maxWidth: Self.drawingSides.upperBound,
            minHeight: Self.drawingSides.lowerBound, maxHeight: Self.drawingSides.upperBound
        )
        .aspectRatio(1, contentMode: .fit)
    }

    private var text: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(audience.headline)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)

            if let message = audience.message {
                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

/// Where the arrival's mark lands in the header, and what it becomes there.
struct PaywallHeaderSlot: PreferenceKey {
    enum Landing {
        case mark(Anchor<CGRect>)
        case canvas(Anchor<CGRect>)
    }

    typealias Value = Landing?

    static let defaultValue: Value = nil

    static func reduce(value: inout Value, nextValue: () -> Value) {
        value = value ?? nextValue()
    }
}
