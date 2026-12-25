import PencilKit

/// A stroke through `locations` with a 4-point tip, one point every `timeStep` seconds.
func testStroke(
    through locations: [CGPoint],
    createdAt: Date,
    ink: PKInk = PKInk(.pen, color: .black),
    altitude: CGFloat = .pi / 2,
    timeStep: TimeInterval = 0.01
) -> PKStroke {
    let points = locations.enumerated().map { index, location in
        PKStrokePoint(
            location: location,
            timeOffset: TimeInterval(index) * timeStep,
            size: CGSize(width: 4, height: 4),
            opacity: 1,
            force: 1,
            azimuth: 0,
            altitude: altitude
        )
    }
    return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: createdAt))
}
