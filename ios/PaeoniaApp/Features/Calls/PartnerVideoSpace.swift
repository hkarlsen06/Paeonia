import SwiftUI

nonisolated extension CallBubblePlacement {
    /// Portrait cameras usually fit between the players. A sideways camera can use
    /// the full width above them. Keep both shapes centered on the same column.
    func boardColumnVideo(
        for base: CGSize, header: CGRect, scale: CGFloat?, pillHeight: CGFloat
    ) -> PartnerPosition? {
        let top = area.minY + PaeoniaSpacing.space8
        let bottom = header.minY - PaeoniaSpacing.space12
        var spaces: [CGRect] = []
        if let gap = layout.video, gap.maxY > top {
            spaces.append(CGRect(x: gap.minX, y: top, width: gap.width, height: gap.maxY - top))
        }
        if bottom > top {
            spaces.append(CGRect(x: header.minX, y: top, width: header.width, height: bottom - top))
        }
        let obstacles = layout.occupied.filter { $0 != header }
        return bestPicture(in: spaces, avoiding: obstacles, base: base, scale: scale, pillHeight: pillHeight)
    }

    /// Expand only in space known to be clear for the lifetime of this layout.
    /// A quiet message list or a blank part of a drawing can fill up at any time.
    func videoSpace(
        for base: CGSize, edge: HorizontalEdge, scale: CGFloat?, chat: Bool, pillHeight: CGFloat
    ) -> PartnerPosition? {
        let obstacles = chat ? [] : layout.occupied
        let width = PaeoniaSpacing.readableContentWidth
        let chatColumn = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        if let column = chat ? chatColumn : layout.column {
            let gap = PaeoniaSpacing.space12
            let left = area.divided(atDistance: max(0, column.minX - gap - area.minX), from: .minXEdge).slice
            let right = area.divided(atDistance: max(0, area.maxX - column.maxX - gap), from: .maxXEdge).slice
            let sides = edge == .leading ? [left, right] : [right, left]
            if let picture = bestPicture(
                in: sides, avoiding: obstacles, base: base, scale: scale, pillHeight: pillHeight, alignTop: true
            ) { return picture }
        }
        guard !chat else { return nil }
        var spaces: [CGRect] = []
        if let tools = layout.tools {
            let column = CGRect(x: tools.minX, y: area.minY, width: tools.width, height: area.height)
            spaces.append(column)
        }
        if let open = layout.openSpace { spaces.append(open) }
        return bestPicture(in: spaces, avoiding: obstacles, base: base, scale: scale, pillHeight: pillHeight)
    }

    private func bestPicture(
        in spaces: [CGRect], avoiding obstacles: [CGRect], base: CGSize, scale: CGFloat?, pillHeight: CGFloat,
        alignTop: Bool = false
    ) -> PartnerPosition? {
        guard base.width > 0, base.height > 0 else { return nil }
        var best: PartnerPosition?
        for space in spaces {
            let column = space.intersection(area)
            guard !column.isEmpty else { continue }
            var gaps = [column]
            for obstacle in obstacles {
                let block = obstacle.insetBy(dx: -PaeoniaSpacing.space8, dy: -PaeoniaSpacing.space8)
                gaps = gaps.flatMap { $0.aboveAndBelow(block) }
            }
            for gap in gaps {
                let fit = min(scale ?? CallBubble.videoScales.upperBound, gap.width / base.width,
                              (gap.height - pillHeight) / base.height)
                guard fit >= CallBubble.videoScales.lowerBound, fit > (best?.scale ?? 0) else { continue }
                let y = alignTop ? gap.minY + base.height * fit / 2 : gap.midY - pillHeight / 2
                best = PartnerPosition(
                    CGPoint(x: gap.midX, y: y), edge: gap.midX < area.midX ? .leading : .trailing,
                    scale: fit, docked: true)
            }
        }
        return best
    }
}

private nonisolated extension CGRect {
    func aboveAndBelow(_ obstacle: CGRect) -> [CGRect] {
        guard intersects(obstacle) else { return [self] }
        var parts: [CGRect] = []
        if obstacle.minY > minY { parts.append(divided(atDistance: obstacle.minY - minY, from: .minYEdge).slice) }
        if obstacle.maxY < maxY { parts.append(divided(atDistance: maxY - obstacle.maxY, from: .maxYEdge).slice) }
        return parts
    }
}
