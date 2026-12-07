import SwiftUI

nonisolated enum PaywallArrivalPhase: Equatable, Sendable {
    case playing
    case handingOff
    case landed

    static func at(_ time: TimeInterval) -> PaywallArrivalPhase {
        if time < PaywallArrivalScore.paywallEnters { return .playing }
        return time < PaywallArrivalScore.end ? .handingOff : .landed
    }
}

nonisolated enum PaywallArrivalEvent: Equatable, Sendable {
    case haptics
    case contact
    case handOff
    case land

    static var schedule: [(time: TimeInterval, event: PaywallArrivalEvent)] {
        [
            (0, .haptics),
            (PaywallArrivalBeat.dock.start, .contact),
            (PaywallArrivalScore.paywallEnters, .handOff),
            (PaywallArrivalScore.end, .land),
        ]
    }
}

// MARK: - Inputs

/// The space the piece plays in, in the overlay's coordinates, which fill the window.
nonisolated struct PaywallArrivalGeometry: Equatable, Sendable {
    var size: CGSize
    var safeArea: EdgeInsets
    /// Nil until the paywall header lays out.
    var headerSlot: CGRect?
}

// MARK: - The function

private typealias Score = PaywallArrivalScore

nonisolated enum PaywallArrivalTimeline {
    /// The frame `time` seconds after setup finished. From `handOffLanded` on, with a header
    /// slot, the mark is `.fitting(slot)` exactly, which is what the header draws, so the cut to
    /// the header's own mark shows no change.
    static func frame(at time: TimeInterval, in geometry: PaywallArrivalGeometry) -> PaywallArrivalFrame {
        let stage = ArrivalStage(geometry)
        var frame = PaywallArrivalFrame()
        frame.seed = seed(at: time, on: stage)
        frame.petals = petals(at: time, on: stage)
        frame.echoes = echoes(at: time, on: stage)
        if time < PaywallArrivalBeat.oneHalf.start { return frame }
        if time < PaywallArrivalBeat.dock.start {
            let left = pose(of: .left, at: time, on: stage)
            let right = pose(of: .right, at: time, on: stage)
            frame.mark = .apart(left: left, right: right)
            frame.glow = glow(behind: left, of: Score.left, at: time)
            frame.farGlow = glow(behind: right, of: Score.right, at: time)
        } else if time < PaywallArrivalBeat.handOff.start {
            let mark = docked(at: time, on: stage)
            frame.mark = .assembled(mark)
            frame.glow = bloom(behind: mark, at: time)
            frame.ring = ring(around: mark, at: time, on: stage)
            frame.sweep = sweep(over: mark, at: time)
        } else if let slot = geometry.headerSlot, time >= Score.handOffLanded {
            frame.mark = .fitting(slot)
        } else {
            let mark = handOff(at: time, on: stage, to: geometry.headerSlot)
            frame.mark = .assembled(mark)
            frame.glow = bloom(behind: mark, at: time)
        }
        return frame
    }
}

// MARK: - Halves

private nonisolated extension PaywallArrivalTimeline {
    static func placement(of side: PaeoniaMarkPaths.Half, at time: TimeInterval, on stage: ArrivalStage)
        -> HalfPlacement {
        let score = Score.half(side)
        let docked = HalfGeometry.of(side).docked
        let turn = score.turn(time) * .pi / 180
        let reach = score.radius(time) * stage.scale
        let float = score.float(time)
        let cycle = 2 * .pi * (time / Score.floatPeriod + score.floatPhase)
        return HalfPlacement(
            side: side,
            center: CGPoint(
                x: stage.dock.x + (docked.dx * cos(turn) - docked.dy * sin(turn)) * reach,
                y: stage.dock.y + (docked.dx * sin(turn) + docked.dy * cos(turn)) * reach
                    - float * Score.floatHeight * sin(cycle)),
            rotation: (score.rotation(time) + float * Score.floatTilt * sin(cycle * 0.77)) * .pi / 180,
            scale: stage.scale * score.scale(time))
    }

    static func pose(of side: PaeoniaMarkPaths.Half, at time: TimeInterval, on stage: ArrivalStage)
        -> PaeoniaMarkHalfPose {
        let score = Score.half(side)
        let geometry = HalfGeometry.of(side)
        let now = placement(of: side, at: time, on: stage)
        let lag = Score.followThrough(time)
        let lightThen = placement(of: side, at: time - lag * Score.lightPetalLag, on: stage)
        let sideThen = placement(of: side, at: time - lag * Score.sidePetalLag, on: stage)
        return PaeoniaMarkHalfPose(
            center: now.center,
            scale: now.scale,
            rotation: .radians(now.rotation),
            blur: score.blur(time) * stage.scale,
            opacity: score.opacity(time),
            pieces: PaeoniaMarkPieces(
                sidePetal: piece(
                    score.sidePetal, at: time, along: geometry.outward,
                    plus: now.slide(of: geometry.sidePetal, toward: sideThen, cap: Score.sidePetalTrailCap)),
                darkFold: piece(score.darkFold, at: time, along: .zero, plus: .zero),
                lightPetal: piece(
                    score.lightPetal, at: time, along: geometry.fold,
                    plus: now.slide(of: geometry.lightPetal, toward: lightThen, cap: Score.lightPetalTrailCap))))
    }

    static func piece(
        _ piece: Score.Piece, at time: TimeInterval, along direction: CGVector, plus trail: CGVector
    ) -> PaeoniaMarkPieces.Piece {
        let slide = piece.slide(time)
        return PaeoniaMarkPieces.Piece(
            opacity: piece.opacity(time),
            scale: piece.scale(time),
            slide: CGVector(dx: direction.dx * slide + trail.dx, dy: direction.dy * slide + trail.dy))
    }

    static func echoes(at time: TimeInterval, on stage: ArrivalStage) -> [PaeoniaMarkPose] {
        let travel = PaywallArrivalBeat.comingTogether.start..<PaywallArrivalBeat.dock.start
        guard time >= travel.lowerBound, time < travel.upperBound + (Score.echoOffsets.last ?? 0) else { return [] }
        let now = (left: placement(of: .left, at: min(time, travel.upperBound), on: stage),
                   right: placement(of: .right, at: min(time, travel.upperBound), on: stage))
        return Score.echoOffsets.indices.reversed().compactMap { index in
            let then = time - Score.echoOffsets[index]
            guard travel.contains(then) else { return nil }
            let opacity = Score.echoOpacity[index]
            return .apart(
                left: echo(pose(of: .left, at: then, on: stage), behind: now.left, opacity: opacity, stage),
                right: echo(pose(of: .right, at: then, on: stage), behind: now.right, opacity: opacity, stage))
        }
    }

    static func echo(_ pose: PaeoniaMarkHalfPose, behind now: HalfPlacement, opacity: Double, _ stage: ArrivalStage)
        -> PaeoniaMarkHalfPose {
        let gap = hypot(pose.center.x - now.center.x, pose.center.y - now.center.y)
        var echo = pose
        echo.opacity *= opacity * min(1, gap / max(Score.echoSpread * stage.scale, 0.001))
        echo.blur = max(pose.blur, gap * Score.echoBlur)
        return echo
    }

    static func glow(behind half: PaeoniaMarkHalfPose, of score: Score.Half, at time: TimeInterval)
        -> PaywallArrivalFrame.Glow? {
        let opacity = score.glow(time) * half.opacity
        guard opacity > 0 else { return nil }
        return PaywallArrivalFrame.Glow(
            center: half.center, radius: PaeoniaMarkPaths.bounds.width * half.scale * Score.halfGlowRadius,
            opacity: opacity)
    }
}

// MARK: - The assembled mark

private nonisolated extension PaywallArrivalTimeline {
    static func docked(at time: TimeInterval, on stage: ArrivalStage) -> PaeoniaMarkAssembledPose {
        PaeoniaMarkAssembledPose(
            center: CGPoint(x: stage.dock.x - Score.recoil(time) * stage.scale, y: stage.dock.y),
            scale: stage.scale * Score.breath(time),
            inward: Score.inward(time))
    }

    static func bloom(behind mark: PaeoniaMarkAssembledPose, at time: TimeInterval) -> PaywallArrivalFrame.Glow? {
        let opacity = Score.bloom(time) * mark.opacity
        guard opacity > 0 else { return nil }
        return PaywallArrivalFrame.Glow(
            center: mark.center, radius: PaeoniaMarkPaths.bounds.width * mark.scale * Score.bloomRadius,
            opacity: opacity)
    }

    static func ring(around mark: PaeoniaMarkAssembledPose, at time: TimeInterval, on stage: ArrivalStage)
        -> PaywallArrivalFrame.Ring? {
        let opacity = Score.ringOpacity(time)
        guard opacity > 0 else { return nil }
        return PaywallArrivalFrame.Ring(
            center: mark.center,
            radius: Score.ringRadius(time) * PaeoniaMarkPaths.bounds.width / 2 * stage.scale,
            lineWidth: Score.ringWidth(time) * stage.scale,
            opacity: opacity)
    }

    static func sweep(over mark: PaeoniaMarkAssembledPose, at time: TimeInterval) -> PaywallArrivalFrame.Sweep? {
        let progress = Score.sweep(time)
        guard progress > 0, progress < 1 else { return nil }
        let width = PaeoniaMarkPaths.bounds.width * mark.scale
        let height = PaeoniaMarkPaths.bounds.height * mark.scale
        let band = width * Score.sweepWidth
        let clearance = width / 2 + height / 2 * tan(Score.sweepAngle.radians) + band / 2
        return PaywallArrivalFrame.Sweep(
            mark: mark,
            center: CGPoint(x: mark.center.x - clearance + 2 * clearance * progress, y: mark.center.y),
            angle: Score.sweepAngle,
            width: band,
            length: height * 1.5 / cos(Score.sweepAngle.radians),
            opacity: Score.sweepOpacity)
    }

    static func handOff(at time: TimeInterval, on stage: ArrivalStage, to slot: CGRect?) -> PaeoniaMarkAssembledPose {
        guard let slot else {
            let fade = Score.handOffFadeWithoutSlot(time)
            let rise = fade * Score.handOffRiseWithoutSlot * stage.scale
            return PaeoniaMarkAssembledPose(
                center: CGPoint(x: stage.dock.x, y: stage.dock.y - rise), scale: stage.scale, opacity: 1 - fade)
        }
        let progress = Score.handOff(time)
        let rest = 1 - progress
        let target = CGPoint(x: slot.midX, y: slot.midY)
        let targetScale = slot.width / PaeoniaMarkPaths.bounds.width
        let bow = Score.handOffBow
        let control = CGPoint(
            x: (stage.dock.x + target.x) / 2 - (target.y - stage.dock.y) * bow,
            y: (stage.dock.y + target.y) / 2 + (target.x - stage.dock.x) * bow)
        let scale = stage.scale > 0 && targetScale > 0
            ? stage.scale * pow(targetScale / stage.scale, progress)
            : stage.scale + (targetScale - stage.scale) * progress
        return PaeoniaMarkAssembledPose(
            center: CGPoint(
                x: rest * rest * stage.dock.x + 2 * rest * progress * control.x + progress * progress * target.x,
                y: rest * rest * stage.dock.y + 2 * rest * progress * control.y + progress * progress * target.y),
            scale: scale)
    }
}

// MARK: - Seed and petals

private nonisolated extension PaywallArrivalTimeline {
    static func seed(at time: TimeInterval, on stage: ArrivalStage) -> PaywallArrivalFrame.Seed? {
        let opacity = Score.seedOpacity(time)
        guard opacity > 0 else { return nil }
        let start = stage.seed
        let end = HalfGeometry.left.darkFold.applying(
            placement(of: .left, at: PaywallArrivalBeat.oneHalf.start, on: stage).transform)
        let rise = abs(start.y - end.y)
        let launch = CGPoint(x: start.x, y: start.y - rise * Score.seedLaunch)
        let hook = CGPoint(x: end.x + rise * Score.seedHook.dx, y: end.y + rise * Score.seedHook.dy)
        func arc(_ progress: Double) -> CGPoint {
            let rest = 1 - progress
            let weights = (rest * rest * rest, 3 * rest * rest * progress, 3 * rest * progress * progress)
            let last = progress * progress * progress
            return CGPoint(
                x: weights.0 * start.x + weights.1 * launch.x + weights.2 * hook.x + last * end.x,
                y: weights.0 * start.y + weights.1 * launch.y + weights.2 * hook.y + last * end.y)
        }
        let progress = Score.lift(time)
        let earlier = Score.lift(time - Score.seedTrail)
        let head = arc(progress)
        let tail = arc(earlier)
        let middle = arc((earlier + progress) / 2)
        let bend = CGPoint(x: 2 * middle.x - (tail.x + head.x) / 2, y: 2 * middle.y - (tail.y + head.y) / 2)
        return PaywallArrivalFrame.Seed(
            center: head,
            radius: Score.seedRadius(time) * stage.scale,
            glow: Score.seedGlow(time) * stage.scale,
            opacity: opacity,
            trail: progress - earlier > 0.001 ? PaywallArrivalFrame.Trail(start: tail, control: bend, end: head) : nil)
    }

    static func petals(at time: TimeInterval, on stage: ArrivalStage) -> [PaywallArrivalFrame.Petal] {
        var petals: [PaywallArrivalFrame.Petal] = []
        for index in Score.shedPetals.indices {
            if let petal = shedPetal(index, at: time, on: stage) { petals.append(petal) }
        }
        for index in 0..<Score.burstCount {
            if let petal = burstPetal(index, at: time, on: stage) { petals.append(petal) }
        }
        return petals
    }

    static func shedPetal(_ index: Int, at time: TimeInterval, on stage: ArrivalStage) -> PaywallArrivalFrame.Petal? {
        let (side, born) = Score.shedPetals[index]
        let age = time - born
        guard age >= 0, age < Score.shedLifetime else { return nil }
        let tip = HalfGeometry.of(side).sidePetal
        let then = placement(of: side, at: born, on: stage)
        let start = tip.applying(then.transform)
        let before = tip.applying(placement(of: side, at: born - 1 / 60, on: stage).transform)
        let kick = (dice(index, 1) - 0.5) * 120 * stage.scale
        let glide = (1 - exp(-Score.petalDrag * age)) / Score.petalDrag
        let carry = Score.shedCarry * 60
        return PaywallArrivalFrame.Petal(
            center: CGPoint(
                x: start.x + ((start.x - before.x) * carry - kick * 0.4) * glide,
                y: start.y + ((start.y - before.y) * carry + kick) * glide
                    + Score.petalSink * stage.scale * age * age / 2),
            scale: max(then.scale, stage.scale * 0.7) * petal(size: dice(index, 2)),
            rotation: .radians(then.rotation + dice(index, 3) * 2 * .pi + (dice(index, 4) - 0.5) * 9 * glide),
            fill: petal(fill: dice(index, 5)),
            opacity: Score.half(side).opacity(born) * fade(age, over: Score.shedLifetime))
    }

    static func burstPetal(_ index: Int, at time: TimeInterval, on stage: ArrivalStage) -> PaywallArrivalFrame.Petal? {
        let roll = { (draw: Double) in dice(index, draw + 10) }
        let age = time - PaywallArrivalBeat.dock.start - roll(1) * 0.05
        guard age >= 0, age < Score.burstLifetime else { return nil }
        let angle = (Double(index) + roll(2) * 0.6 - 0.3) / Double(Score.burstCount) * 2 * .pi
        let halfWidth = PaeoniaMarkPaths.bounds.width / 2 * stage.scale
        let halfHeight = PaeoniaMarkPaths.bounds.height / 2 * stage.scale
        let reach = Score.burstReach.lowerBound + (Score.burstReach.upperBound - Score.burstReach.lowerBound) * roll(3)
        let glide = (1 - exp(-Score.petalDrag * age)) / Score.petalDrag
        let travel = reach * halfWidth * glide / ((1 - exp(-Score.petalDrag * Score.burstLifetime)) / Score.petalDrag)
        return PaywallArrivalFrame.Petal(
            center: CGPoint(
                x: stage.dock.x + cos(angle) * (halfWidth * 0.45 + travel),
                y: stage.dock.y + sin(angle) * (halfHeight * 0.45 + travel)
                    + Score.petalSink * stage.scale * age * age / 2),
            scale: stage.scale * petal(size: roll(4)),
            rotation: .radians(angle + .pi / 2 + (roll(5) - 0.5) * 1.2 + (roll(6) - 0.5) * 9 * glide),
            fill: petal(fill: roll(7)),
            opacity: fade(age, over: Score.burstLifetime))
    }

    static func dice(_ index: Int, _ draw: Double) -> Double {
        let seed = Double(Score.petalSeed % 9_973)
        let noise = sin(Double(index) * 12.9898 + draw * 78.233 + seed) * 43_758.5453
        return noise - floor(noise)
    }

    static func petal(size roll: Double) -> CGFloat {
        Score.petalSize.lowerBound + (Score.petalSize.upperBound - Score.petalSize.lowerBound) * roll
    }

    static func petal(fill roll: Double) -> PaeoniaMarkPaths.Role {
        switch Int(roll * 3) {
        case 0: .sidePetal
        case 1: .darkFold
        default: .lightPetal
        }
    }

    static func fade(_ age: TimeInterval, over lifetime: TimeInterval) -> Double {
        min(1, age / 0.04) * pow(1 - age / lifetime, 1.4)
    }
}

// MARK: - Resolved geometry

private nonisolated struct ArrivalStage {
    let dock: CGPoint
    let scale: CGFloat
    let seed: CGPoint

    init(_ geometry: PaywallArrivalGeometry) {
        let size = geometry.size
        let column = min(size.width - 2 * PaeoniaSpacing.screenHorizontalPadding, PaeoniaSpacing.focusedContentWidth)
        let width = min(max(column, 0) * PaywallArrivalScore.markWidthOfColumn, PaywallArrivalScore.markMaxWidth)
        scale = width / PaeoniaMarkPaths.bounds.width
        dock = CGPoint(x: size.width / 2, y: size.height * PaywallArrivalScore.dockHeight)
        seed = CGPoint(
            x: size.width / 2,
            y: size.height - geometry.safeArea.bottom - PaeoniaSpacing.space16 - PaeoniaSpacing.buttonHeight / 2)
    }
}

private nonisolated struct HalfPlacement {
    let side: PaeoniaMarkPaths.Half
    let center: CGPoint
    let rotation: Double
    let scale: CGFloat

    var transform: CGAffineTransform {
        let anchor = HalfGeometry.of(side).anchor
        return CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: rotation)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    func slide(of anchor: CGPoint, toward earlier: HalfPlacement, cap: CGFloat) -> CGVector {
        let there = anchor.applying(earlier.transform).applying(transform.inverted())
        let offset = CGVector(dx: there.x - anchor.x, dy: there.y - anchor.y)
        let length = hypot(offset.dx, offset.dy)
        guard length > 0.0001 else { return .zero }
        let eased = cap * tanh(length / cap) / length
        return CGVector(dx: offset.dx * eased, dy: offset.dy * eased)
    }
}

private nonisolated struct HalfGeometry {
    let anchor: CGPoint
    let sidePetal: CGPoint
    let darkFold: CGPoint
    let lightPetal: CGPoint
    let docked: CGVector
    let outward: CGVector
    let fold: CGVector

    static let left = HalfGeometry(.left)
    static let right = HalfGeometry(.right)

    static func of(_ side: PaeoniaMarkPaths.Half) -> HalfGeometry { side == .left ? left : right }

    private init(_ side: PaeoniaMarkPaths.Half) {
        let pieces = PaeoniaMarkPaths.pieces(of: side)
        func center(of role: PaeoniaMarkPaths.Role) -> CGPoint {
            pieces.first { $0.role == role }?.anchor ?? .zero
        }
        func unit(_ dx: CGFloat, _ dy: CGFloat) -> CGVector {
            let length = hypot(dx, dy)
            return length > 0 ? CGVector(dx: dx / length, dy: dy / length) : .zero
        }
        let mark = PaeoniaMarkPaths.bounds
        anchor = PaeoniaMarkPaths.anchor(of: side)
        sidePetal = center(of: .sidePetal)
        darkFold = center(of: .darkFold)
        lightPetal = center(of: .lightPetal)
        docked = CGVector(dx: anchor.x - mark.midX, dy: anchor.y - mark.midY)
        outward = unit(sidePetal.x - anchor.x, sidePetal.y - anchor.y)
        let turned: CGFloat = side == .left ? 1 : -1
        fold = unit(66.25 * turned, 32.38 * turned)
    }
}
