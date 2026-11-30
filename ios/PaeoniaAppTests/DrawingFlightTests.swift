import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct DrawingFlightTests {
    private let canvas = CGRect(x: 0, y: 100, width: 300, height: 300)

    private func picture() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }
    }

    @Test func withoutAFlightEveryScreenShowsAtOnce() {
        let flight = DrawingFlight()

        #expect(flight.drawing == nil)
        #expect(flight.arrival == .landed)
        #expect(!flight.coversSteps)
    }

    @Test func aLaunchStartsOnTheCanvasAndHoldsTheSteps() {
        let flight = DrawingFlight()
        let drawing = picture()

        flight.launch(drawing, from: canvas, reduceMotion: false)

        #expect(flight.drawing === drawing)
        #expect(flight.arrival == .onCanvas)
        #expect(flight.coversSteps)
    }

    @Test func reduceMotionLandsAtOnce() {
        let flight = DrawingFlight()

        flight.launch(picture(), from: canvas, reduceMotion: true)

        #expect(flight.arrival == .landed)
        #expect(flight.coversSteps)
    }

    @Test func aSecondLaunchReplacesTheFirst() {
        let flight = DrawingFlight()
        let second = picture()

        flight.launch(picture(), from: canvas, reduceMotion: false)
        flight.launch(second, from: canvas, reduceMotion: false)

        #expect(flight.drawing === second)
        #expect(flight.arrival == .onCanvas)
    }

    @Test func resetForgetsTheDrawing() {
        let flight = DrawingFlight()
        flight.launch(picture(), from: canvas, reduceMotion: false)

        flight.reset()

        #expect(flight.drawing == nil)
        #expect(flight.arrival == .landed)
    }
}
