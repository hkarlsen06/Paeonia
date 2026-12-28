import CoreLocation
import Foundation
import MapKit
import Observation

/// Names the spot under the pin of "Choose on the map".
@Observable
final class MemoryPlaceMapModel {
    /// The spot under the pin, which is what gets saved.
    private(set) var center: CLLocationCoordinate2D?
    private(set) var place: MemoryPlace?
    private(set) var failure: PaeoniaFailure?
    private(set) var isLoading = false
    private(set) var hasNoName = false
    /// The spot the latest name, or the lack of one, belongs to.
    @ObservationIgnored private var namedSpot: CLLocationCoordinate2D?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    private let timeLimit: Duration
    private let lookup: (CLLocationCoordinate2D) async throws -> MemoryPlace?

    init(
        timeLimit: Duration = .seconds(10),
        lookup: @escaping (CLLocationCoordinate2D) async throws -> MemoryPlace? = MemoryPlaceLookup.cityPlace
    ) {
        self.timeLimit = timeLimit
        self.lookup = lookup
    }

    /// The map moves. A name goes away once the pin is on another spot, and the next one comes when
    /// the map stops (`select`).
    func move(to coordinate: CLLocationCoordinate2D, span: MKCoordinateSpan) {
        guard isNewSpot(coordinate, span: span) else { return }
        stopLookup()
        center = coordinate
        clear()
        isLoading = true
    }

    /// The map stopped with the pin on `coordinate`, while `span` was on screen.
    func select(_ coordinate: CLLocationCoordinate2D, span: MKCoordinateSpan) {
        center = coordinate
        if isNewSpot(coordinate, span: span) {
            find()
        } else if let place {
            self.place = place.moved(to: coordinate)
        }
    }

    func retry() {
        guard center != nil else { return }
        find()
    }

    /// The map went off screen. `resume` looks again if there is still no answer.
    func cancel() {
        stopLookup()
        isLoading = false
    }

    func resume() {
        guard center != nil, place == nil, failure == nil, !hasNoName, !isLoading else { return }
        find()
    }

    /// A map reports the same spot again with small differences when it zooms or its frame changes.
    /// Within a hundredth of what is on screen, a few points, it keeps the name it has.
    private func isNewSpot(_ coordinate: CLLocationCoordinate2D, span: MKCoordinateSpan) -> Bool {
        guard let namedSpot else { return true }
        return abs(coordinate.latitude - namedSpot.latitude) > span.latitudeDelta / 100
            || abs(coordinate.longitude - namedSpot.longitude) > span.longitudeDelta / 100
    }

    private func find() {
        guard let spot = center else { return }
        stopLookup()
        clear()
        namedSpot = spot
        isLoading = true
        let task = Task {
            do {
                let found = try await lookup(spot)
                guard !Task.isCancelled else { return }
                // The pin can have moved a little meanwhile.
                place = center.flatMap { found?.moved(to: $0) }
                hasNoName = found == nil
            } catch {
                guard !Task.isCancelled else { return }
                failure = PaeoniaFailure(error)
            }
            finish()
        }
        self.task = task
        // Not part of the lookup, because one that never answers may not notice that it's cancelled.
        timeout = Task {
            try? await Task.sleep(for: timeLimit)
            guard !Task.isCancelled else { return }
            task.cancel()
            failure = .other
            finish()
        }
    }

    private func finish() {
        isLoading = false
        timeout?.cancel()
        timeout = nil
    }

    private func stopLookup() {
        task?.cancel()
        task = nil
        timeout?.cancel()
        timeout = nil
    }

    private func clear() {
        namedSpot = nil
        place = nil
        failure = nil
        hasNoName = false
    }
}

private extension MemoryPlace {
    func moved(to coordinate: CLLocationCoordinate2D) -> MemoryPlace {
        MemoryPlace(
            name: name, latitude: coordinate.latitude, longitude: coordinate.longitude,
            city: city, countryCode: countryCode
        )
    }
}
