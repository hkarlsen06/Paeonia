import SwiftUI

/// The scrolling content of a screen in `PaeoniaScreenFrame`. Content shorter than
/// the space above the bottom bar sits a little above the middle of it, where the
/// eye lands first. Taller content, such as at large text sizes, scrolls from the top.
package struct PaeoniaScreenScroll<Content: View>: View {
    @ViewBuilder package let content: Content

    package init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    package var body: some View {
        ScrollView {
            content
                .padding(.vertical, PaeoniaSpacing.space24)
                .frame(maxWidth: .infinity)
        }
        // Let the first layout place short content. A height read after that layout
        // briefly put the whole step at the top of the screen.
        .defaultScrollAnchor(.paeoniaOpticalCenter, for: .alignment)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension UnitPoint {
    package static let paeoniaOpticalCenter = UnitPoint(x: 0.5, y: 0.4)
}

extension View {
    /// Grows the view to `height` and sets its content a little above the middle:
    /// two fifths of the free space above it and three fifths below. A geometric
    /// middle looks low on a phone, because the bottom bar weighs the screen down.
    /// Without a height it takes the room its stack has left.
    package func paeoniaOpticallyCentered(in height: CGFloat? = nil) -> some View {
        frame(
            maxWidth: .infinity,
            minHeight: height,
            maxHeight: height == nil ? .infinity : nil,
            alignment: Alignment(horizontal: .center, vertical: .paeoniaOpticalCenter)
        )
    }
}

private extension VerticalAlignment {
    enum PaeoniaOpticalCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions.height * UnitPoint.paeoniaOpticalCenter.y
        }
    }

    static let paeoniaOpticalCenter = VerticalAlignment(PaeoniaOpticalCenter.self)
}
