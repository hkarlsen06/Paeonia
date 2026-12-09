import SwiftUI

/// Everything on screen at one moment of the arrival, in the overlay's points.
nonisolated struct PaywallArrivalFrame: Equatable, Sendable {
    var farGlow: Glow?
    var glow: Glow?
    var ring: Ring?
    var petals: [Petal] = []
    var echoes: [PaeoniaMarkPose] = []
    var mark: PaeoniaMarkPose?
    var sweep: Sweep?
    var seed: Seed?

    struct Glow: Equatable, Sendable {
        var center: CGPoint
        var radius: CGFloat
        var opacity: Double
    }

    struct Ring: Equatable, Sendable {
        var center: CGPoint
        var radius: CGFloat
        var lineWidth: CGFloat
        var opacity: Double
    }

    struct Sweep: Equatable, Sendable {
        var mark: PaeoniaMarkAssembledPose
        var center: CGPoint
        var angle: Angle
        var width: CGFloat
        var length: CGFloat
        var opacity: Double
    }

    struct Petal: Equatable, Sendable {
        var center: CGPoint
        var scale: CGFloat
        var rotation: Angle
        var fill: PaeoniaMarkPaths.Role
        var opacity: Double
    }

    struct Seed: Equatable, Sendable {
        var center: CGPoint
        var radius: CGFloat
        var glow: CGFloat
        var opacity: Double
        var trail: Trail?
    }

    struct Trail: Equatable, Sendable {
        var start: CGPoint
        var control: CGPoint
        var end: CGPoint
    }
}

extension GraphicsContext {
    func drawPaywallArrival(_ frame: PaywallArrivalFrame) {
        var light = self
        light.blendMode = .plusLighter
        if let glow = frame.farGlow { light.drawArrivalGlow(glow, in: ArrivalInk.glow) }
        if let glow = frame.glow { light.drawArrivalGlow(glow, in: ArrivalInk.glow) }
        if let ring = frame.ring { light.drawArrivalRing(ring) }
        for petal in frame.petals { drawArrivalPetal(petal) }
        for echo in frame.echoes { drawPaeoniaMark(echo) }
        if let mark = frame.mark { drawPaeoniaMark(mark) }
        if let sweep = frame.sweep { light.drawArrivalSweep(sweep) }
        if let seed = frame.seed { light.drawArrivalSeed(seed) }
    }
}

private extension GraphicsContext {
    func drawArrivalGlow(_ glow: PaywallArrivalFrame.Glow, in gradient: Gradient) {
        guard glow.radius > 0 else { return }
        var context = self
        context.opacity *= glow.opacity
        context.translateBy(x: glow.center.x, y: glow.center.y)
        context.scaleBy(x: glow.radius, y: glow.radius)
        context.fill(ArrivalInk.disc, with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1))
    }

    func drawArrivalRing(_ ring: PaywallArrivalFrame.Ring) {
        let reach = ring.radius + ring.lineWidth * 2
        guard reach > 0 else { return }
        var context = self
        context.opacity *= ring.opacity
        context.translateBy(x: ring.center.x, y: ring.center.y)
        context.scaleBy(x: reach, y: reach)
        context.fill(
            ArrivalInk.disc,
            with: .radialGradient(
                ArrivalInk.ring, center: .zero, startRadius: max(0, ring.radius - ring.lineWidth * 2) / reach,
                endRadius: 1))
    }

    func drawArrivalSweep(_ sweep: PaywallArrivalFrame.Sweep) {
        var context = self
        context.clip(to: PaeoniaMarkPaths.outline(of: sweep.mark))
        context.opacity *= sweep.opacity
        context.translateBy(x: sweep.center.x, y: sweep.center.y)
        context.rotate(by: sweep.angle)
        context.scaleBy(x: sweep.width, y: sweep.length)
        context.fill(
            ArrivalInk.square,
            with: .linearGradient(ArrivalInk.band, startPoint: CGPoint(x: -0.5, y: 0), endPoint: CGPoint(x: 0.5, y: 0)))
    }

    func drawArrivalPetal(_ petal: PaywallArrivalFrame.Petal) {
        guard let shape = ArrivalInk.petal else { return }
        var context = self
        context.opacity *= petal.opacity
        context.translateBy(x: petal.center.x, y: petal.center.y)
        context.rotate(by: petal.rotation)
        context.scaleBy(x: petal.scale, y: petal.scale)
        context.translateBy(x: -shape.anchor.x, y: -shape.anchor.y)
        context.fill(shape.path, with: .color(petal.fill.fill))
    }

    func drawArrivalSeed(_ seed: PaywallArrivalFrame.Seed) {
        var context = self
        context.opacity *= seed.opacity
        if let trail = seed.trail, seed.radius > 0 {
            var path = Path()
            path.move(to: trail.start)
            path.addQuadCurve(to: trail.end, control: trail.control)
            context.stroke(
                path,
                with: .linearGradient(ArrivalInk.trail, startPoint: trail.start, endPoint: trail.end),
                style: StrokeStyle(lineWidth: seed.radius * 1.2, lineCap: .round))
        }
        context.drawArrivalGlow(.init(center: seed.center, radius: seed.glow, opacity: 0.7), in: ArrivalInk.glow)
        context.drawArrivalGlow(.init(center: seed.center, radius: seed.radius * 1.8, opacity: 1), in: ArrivalInk.core)
    }
}

private nonisolated enum ArrivalInk {
    static let disc = Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2))
    static let square = Path(CGRect(x: -0.5, y: -0.5, width: 1, height: 1))
    static let petal = PaeoniaMarkPaths.pieces.first { $0.role == .sidePetal }

    private static let mist = PaeoniaPalette.petalMist

    static let glow = Gradient(stops: [
        .init(color: mist, location: 0),
        .init(color: mist.paeoniaShade(.strong), location: 0.22),
        .init(color: mist.paeoniaShade(.soft), location: 0.45),
        .init(color: mist.paeoniaShade(.faint), location: 0.7),
        .init(color: mist.opacity(0), location: 1),
    ])
    static let core = Gradient(stops: [
        .init(color: .white, location: 0),
        .init(color: mist, location: 0.4),
        .init(color: mist.opacity(0), location: 1),
    ])
    static let ring = Gradient(stops: [
        .init(color: mist.opacity(0), location: 0),
        .init(color: mist.paeoniaShade(.soft), location: 0.32),
        .init(color: mist, location: 0.5),
        .init(color: mist.paeoniaShade(.subtle), location: 0.62),
        .init(color: mist.opacity(0), location: 1),
    ])
    static let band = Gradient(stops: [
        .init(color: mist.opacity(0), location: 0),
        .init(color: mist.paeoniaShade(.medium), location: 0.3),
        .init(color: .white, location: 0.5),
        .init(color: mist.paeoniaShade(.medium), location: 0.7),
        .init(color: mist.opacity(0), location: 1),
    ])
    static let trail = Gradient(colors: [mist.opacity(0), mist.paeoniaShade(.dense)])
}
