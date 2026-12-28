import CoreLocation
import Foundation
import MapKit
import Testing
@testable import PaeoniaApp

@MainActor
struct MemoryPlaceMapModelTests {
    /// About 100 km on screen.
    private let span = MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 1)

    @Test func retryUsesTheSelectedCoordinateWithoutMovingTheMap() async throws {
        var shouldFail = true
        let model = MemoryPlaceMapModel { coordinate in
            if shouldFail { throw URLError(.notConnectedToInternet) }
            return MemoryPlace(
                name: "Bergen", latitude: coordinate.latitude, longitude: coordinate.longitude,
                city: nil, countryCode: nil
            )
        }
        let coordinate = CLLocationCoordinate2D(latitude: 60.39, longitude: 5.32)
        model.select(coordinate, span: span)
        await waitUntil { !model.isLoading }
        #expect(model.failure == .offline)
        #expect(model.place == nil)

        shouldFail = false
        model.retry()
        await waitUntil { !model.isLoading }
        let place = try #require(model.place)
        #expect(place.latitude == coordinate.latitude)
        #expect(place.longitude == coordinate.longitude)
        #expect(model.failure == nil)
    }

    @Test func unnamedPointHasACompletedLookupState() async {
        let model = MemoryPlaceMapModel { _ in nil }
        model.select(CLLocationCoordinate2D(latitude: 0, longitude: 0), span: span)
        await waitUntil { !model.isLoading }
        #expect(model.hasNoName)
        #expect(model.failure == nil)
        #expect(model.place == nil)
    }

    @Test func aSpotAtSeaWithAnEmptyNameIsNoPlace() {
        let item = MKMapItem(location: CLLocation(latitude: 67, longitude: 2), address: nil)
        item.name = ""
        #expect(MemoryPlaceLookup.place(from: item) == nil)
        item.name = "Lofoten"
        #expect(MemoryPlaceLookup.place(from: item)?.name == "Lofoten")
    }

    @Test func anOlderLookupCannotReplaceTheNewlySelectedPoint() async throws {
        var held: CheckedContinuation<MemoryPlace?, Never>?
        let model = MemoryPlaceMapModel { coordinate in
            if coordinate.latitude == 1 {
                return await withCheckedContinuation { held = $0 }
            }
            return MemoryPlace(
                name: "New spot", latitude: coordinate.latitude, longitude: coordinate.longitude,
                city: nil, countryCode: nil
            )
        }
        model.select(CLLocationCoordinate2D(latitude: 1, longitude: 1), span: span)
        await waitUntil { held != nil }
        model.select(CLLocationCoordinate2D(latitude: 2, longitude: 2), span: span)
        await waitUntil { !model.isLoading }
        held?.resume(returning: MemoryPlace(name: "Old spot", latitude: 1, longitude: 1, city: nil, countryCode: nil))
        await Task.yield()
        #expect(model.place?.name == "New spot")
        #expect(model.place?.latitude == 2)
    }

    /// A taller or lower footer moved the map's center, which started the next lookup, for ever.
    @Test func aMapThatOnlySettlesKeepsItsAnswer() async throws {
        var lookups = 0
        let model = MemoryPlaceMapModel { _ in
            lookups += 1
            return nil
        }
        model.select(CLLocationCoordinate2D(latitude: 66, longitude: 5), span: span)
        await waitUntil { !model.isLoading }
        for _ in 0 ..< 3 {
            let settled = CLLocationCoordinate2D(latitude: 66.004, longitude: 5.004)
            model.move(to: settled, span: span)
            model.select(settled, span: span)
        }
        #expect(!model.isLoading)
        #expect(model.hasNoName)
        #expect(lookups == 1)
    }

    @Test func theSavedSpotFollowsThePinAndItsNameGoesWithIt() async throws {
        let model = MemoryPlaceMapModel { coordinate in
            MemoryPlace(
                name: "Bergen", latitude: coordinate.latitude, longitude: coordinate.longitude,
                city: nil, countryCode: nil
            )
        }
        model.select(CLLocationCoordinate2D(latitude: 60.39, longitude: 5.32), span: span)
        await waitUntil { !model.isLoading }
        model.select(CLLocationCoordinate2D(latitude: 60.394, longitude: 5.32), span: span)
        #expect(model.place?.name == "Bergen")
        #expect(model.place?.latitude == 60.394)

        model.move(to: CLLocationCoordinate2D(latitude: 60.5, longitude: 5.32), span: span)
        #expect(model.place == nil)
        #expect(model.isLoading)
    }

    @Test func aLookupThatNeverAnswersEnds() async throws {
        var held: CheckedContinuation<MemoryPlace?, Never>?
        let model = MemoryPlaceMapModel(timeLimit: .milliseconds(50)) { _ in
            await withCheckedContinuation { held = $0 }
        }
        model.select(CLLocationCoordinate2D(latitude: 60.39, longitude: 5.32), span: span)
        await waitUntil { !model.isLoading }
        #expect(model.failure == .other)
        held?.resume(returning: MemoryPlace(name: "Late", latitude: 1, longitude: 1, city: nil, countryCode: nil))
        await Task.yield()
        #expect(model.place == nil)
    }

    @Test func theLookupStartsAgainWhenTheMapComesBack() async throws {
        let model = MemoryPlaceMapModel { coordinate in
            MemoryPlace(
                name: "Bergen", latitude: coordinate.latitude, longitude: coordinate.longitude,
                city: nil, countryCode: nil
            )
        }
        model.select(CLLocationCoordinate2D(latitude: 60.39, longitude: 5.32), span: span)
        model.cancel()
        #expect(!model.isLoading)
        model.resume()
        await waitUntil { !model.isLoading }
        #expect(model.place?.name == "Bergen")
    }
}
