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
    let hidesMark: Bool
    let isEntranceReady: Bool

    @Environment(\.compactPaywall) private var compact

    private static let drawingSides: ClosedRange<CGFloat> = 56...160

    private var markWidth: CGFloat {
        drawing == .none && !compact ? 72 : 56
    }

    var body: some View {
        VStack(spacing: compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space20) {
            VStack(spacing: PaeoniaSpacing.space8) {
                markSlot
                if drawing != .none {
                    drawingSquare
                        .screenEntrance(order: 1, isReady: isEntranceReady)
                        .transition(.opacity)
                }
            }

            text
                .screenEntrance(order: 1, isReady: isEntranceReady)
        }
    }

    private var markSlot: some View {
        PaeoniaMarkView()
            .animation(nil) { $0.opacity(hidesMark ? 0 : 1) }
            .screenEntrance(order: 0, isReady: isEntranceReady || hidesMark)
            .frame(
                width: markWidth,
                height: markWidth * PaeoniaMarkPaths.bounds.height / PaeoniaMarkPaths.bounds.width
            )
            .anchorPreference(key: PaywallHeaderMarkSlot.self, value: .bounds) { $0 }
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

struct PaywallHeaderMarkSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
