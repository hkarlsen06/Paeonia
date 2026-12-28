import UIKit

/// Fades out the title and the buttons that a notice covers in a navigation bar, which draws them itself. Under
/// a mask they stay in the bar, so VoiceOver still finds them, and a touch the notice lets through still counts.
@MainActor
final class PartnerBarFade {
    /// What a notice covered comes back once the glass has left it, so its end cuts nothing in half on the way.
    static var delayBeforeReturn: TimeInterval {
        UIAccessibility.isReduceMotionEnabled ? 0 : PaeoniaMotion.callOverlayDuration / 2
    }

    private weak var bar: UINavigationBar?
    private let mask = CALayer()
    /// The row, where each title or group of buttons fades as one.
    private let row = CAGradientLayer()
    /// A large title under the row stays as it is.
    private let rest = CALayer()
    private var covered: [Bool] = []
    /// Counts the fades, so only the last one takes the mask away.
    private var fades = 0

    init() {
        row.startPoint = CGPoint(x: 0, y: 0.5)
        row.endPoint = CGPoint(x: 1, y: 0.5)
        rest.backgroundColor = UIColor.black.cgColor
        mask.addSublayer(row)
        mask.addSublayer(rest)
    }

    /// Fades out what `notice` covers in `row`, and brings back the rest.
    func cover(_ notice: ClosedRange<CGFloat>?, in top: PartnerTopRow) {
        fades += 1
        guard let notice, let bar = top.bar else { return uncover() }
        // A button's glass reaches a little past its edge.
        let parts = (top.buttons + [top.title].compactMap(\.self)).sorted { $0.minX < $1.minX }
        let spans = parts.map {
            $0.insetBy(dx: -PaeoniaSpacing.space4, dy: 0).offsetBy(dx: -top.barFrame.minX, dy: -top.barFrame.minY)
        }
        let isCovered = parts.map { ($0.minX ... $0.maxX).overlaps(notice) }
        if self.bar !== bar {
            self.bar?.layer.mask = nil
            self.bar = bar
            covered = spans.map { _ in false }
            row.colors = Self.colors(covered)
            bar.layer.mask = mask
        }
        layOut(spans, in: top.barFrame.size)
        fade(to: isCovered)
    }

    private func uncover() {
        guard let bar else { return }
        let fade = fades
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, fade == fades else { return }
            bar.layer.mask = nil
            self.bar = nil
        }
        self.fade(to: covered.map { _ in false })
        CATransaction.commit()
    }

    private func layOut(_ spans: [CGRect], in size: CGSize) {
        // The status bar's part of the background lies above the bar.
        let above: CGFloat = 200
        let bottom = (spans.map(\.maxY).max() ?? 0) + PaeoniaSpacing.space8
        var end: CGFloat = 0
        let edges = spans.flatMap { span in
            let start = max(end, span.minX)
            end = max(start, span.maxX)
            return [start, start, end, end]
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = CGRect(origin: .zero, size: size)
        row.frame = CGRect(x: 0, y: -above, width: size.width, height: above + bottom)
        rest.frame = CGRect(x: 0, y: bottom, width: size.width, height: max(0, size.height - bottom) + above)
        row.locations = ([0] + edges.map { min(1, $0 / size.width) } + [1]).map { NSNumber(value: $0) }
        CATransaction.commit()
    }

    private func fade(to isCovered: [Bool]) {
        let isBack = zip(isCovered, covered).contains { !$0 && $1 }
        covered = isCovered
        let old = row.presentation()?.colors ?? row.colors
        let colors = Self.colors(isCovered)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        row.colors = colors
        CATransaction.commit()
        row.removeAnimation(forKey: "colors")
        // With another title or button in the row, there is nothing to fade from.
        guard old?.count == colors.count else { return }
        let animation = CABasicAnimation(keyPath: "colors")
        animation.fromValue = old
        animation.toValue = colors
        animation.duration = isBack ? PaeoniaMotion.motionDefault : PaeoniaMotion.motionFast
        if isBack {
            animation.beginTime = CACurrentMediaTime() + Self.delayBeforeReturn
            animation.fillMode = .backwards
        }
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        row.add(animation, forKey: "colors")
    }

    private static func colors(_ isCovered: [Bool]) -> [CGColor] {
        let shown = UIColor.black.cgColor
        let hidden = UIColor.black.withAlphaComponent(0).cgColor
        return [shown] + isCovered.flatMap { [shown, $0 ? hidden : shown, $0 ? hidden : shown, shown] } + [shown]
    }
}
