import SwiftUI

extension HomeMapLayout {
    static var headerHeight: CGFloat {
        PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space12
    }

    /// The system edge snaps to the height of the extra distance line.
    /// Measure the full bar, then reveal the line and its material together.
    func scrollingBar(_ couple: HomeMapCouple?, topInset: CGFloat, atTop: Bool) -> some View {
        // Keep one bar measuring its height. Otherwise the outgoing two-line
        // bar can report a final height after the single line is back.
        let twoRows = dynamicTypeSize.isAccessibilitySize
        return topBar(couple, topInset: topInset)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: twoRows ? topBarHeight : nil, alignment: .top)
            // The streak can extend above the row into the top inset.
            .mask { Rectangle().padding(.top, -topInset) }
            .background(.ultraThinMaterial.opacity(twoRows && !atTop ? 1 : 0), ignoresSafeAreaEdges: .top)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: atTop)
            .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: topBarHeight)
    }

    func topBar(_ couple: HomeMapCouple?, topInset: CGFloat = PaeoniaSpacing.space8) -> some View {
        let topPadding = max(0, PaeoniaSpacing.space8 - topInset)
        let distanceHeight = topBarHeight - topPadding - Self.headerHeight - PaeoniaSpacing.space8
        // A day-old place stops reading as together while the screen stays open.
        return TimelineView(.everyMinute) { context in
            let hasTitle = hasTitle(couple, at: context.date)
            VStack(spacing: PaeoniaSpacing.space8) {
                header(hasTitle && !dynamicTypeSize.isAccessibilitySize ? AnyView(title(couple)) : nil)
                    .frame(height: PaeoniaSpacing.compactButtonHeight)
                if dynamicTypeSize.isAccessibilitySize, hasTitle {
                    title(couple)
                        .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        // Reveal the extra line as the portraits make room.
                        // Its full height still participates in measurement.
                        .mask(alignment: .top) { Rectangle().frame(height: max(0, distanceHeight)) }
                }
            }
            // The streak moves to the center when the distance disappears.
            .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: hasTitle)
        }
        .contentMargins(for: .container, edges: .horizontal)
        // A side status bar leaves no inset above the controls.
        .padding(.top, topPadding)
        // Leave room below the pill for the bar's glass.
        .padding(.bottom, PaeoniaSpacing.space12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
    }

    /// Together, the map's heart between the avatars says it, so the bar leaves the distance out.
    private func hasTitle(_ couple: HomeMapCouple?, at now: Date) -> Bool {
        couple.map { !$0.isTogether(at: now) } == true
    }

    /// How far apart the couple is.
    @ViewBuilder
    private func title(_ couple: HomeMapCouple?) -> some View {
        if let couple {
            HomeMapDistanceLine(
                current: couple.current,
                partner: couple.partner,
                partnerCoordinate: couple.partner.coordinate,
                partnerWasStaleAtLastRefresh: couple.partnerWasStaleAtLastRefresh,
                partnerName: partnerName,
                compass: compass
            )
            .accessibilityAction(named: Text(.heartsSendAction)) { sendHeart() }
            // A new place pans the map over `homeCameraDuration`, and the distance rolls to match.
            .animation(
                reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: PaeoniaMotion.homeCameraDuration),
                value: [couple.current, couple.partner]
            )
            .transition(.opacity)
        }
    }
}
