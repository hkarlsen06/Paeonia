import SwiftUI

extension HomeMapLayout {
    func topBar(_ couple: HomeMapCouple?) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            header(hasTitle(couple) && !dynamicTypeSize.isAccessibilitySize ? AnyView(title(couple)) : nil)
                .frame(height: PaeoniaSpacing.compactButtonHeight)
            if dynamicTypeSize.isAccessibilitySize, hasTitle(couple) {
                title(couple)
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        // Leave room below the pill for the bar's glass.
        .padding(.bottom, PaeoniaSpacing.space12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
    }

    private func hasTitle(_ couple: HomeMapCouple?) -> Bool {
        hearts?.incomingLine != nil || couple != nil
    }

    /// The partner's hearts while they play, otherwise how far apart the couple is.
    @ViewBuilder
    private func title(_ couple: HomeMapCouple?) -> some View {
        ZStack {
            if let line = hearts?.incomingLine {
                HeartsIncomingLine(text: line)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            } else if let couple {
                HomeMapDistanceLine(
                    current: couple.current,
                    partner: couple.partner,
                    partnerCoordinate: couple.partner.coordinate,
                    partnerWasStaleAtLastRefresh: couple.partnerWasStaleAtLastRefresh,
                    partnerName: partnerName,
                    compass: compass
                )
                .accessibilityAction(named: Text(.heartsSendAction)) { sendHeart() }
                // A new place pans the map over `homeLayoutDuration`, and the distance rolls to match.
                .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: [couple.current, couple.partner])
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: hearts?.incomingLine)
    }

}
