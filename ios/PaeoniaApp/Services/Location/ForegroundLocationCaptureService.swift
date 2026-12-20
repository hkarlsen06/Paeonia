import CoreLocation
import Foundation

nonisolated enum ForegroundLocationCaptureError: Error, Equatable {
    case authorizationDenied
    case unavailable
}

nonisolated enum ForegroundLocationAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

protocol ForegroundLocationCapturing: AnyObject {
    var authorizationState: ForegroundLocationAuthorizationState { get }
    func captureCurrentLocation() async throws -> LocationPoint
    /// A location iOS took after `date`, not one it had from before.
    func captureLocation(takenAfter date: Date) async throws -> LocationPoint
}

extension ForegroundLocationCapturing {
    /// Test and scenario captures opt out of silent restoration unless they
    /// deliberately provide an authorization state.
    var authorizationState: ForegroundLocationAuthorizationState { .notDetermined }

    /// Test and scenario captures make up a new location every time.
    func captureLocation(takenAfter _: Date) async throws -> LocationPoint {
        try await captureCurrentLocation()
    }
}

final class ForegroundLocationCaptureService: NSObject, ForegroundLocationCapturing {
    private let manager = CLLocationManager()
    /// Everyone waiting for the request in flight. A second caller (a foreground
    /// refresh racing a tap, or turning sharing back on while an older fix is
    /// still coming) joins it instead of failing, and every waiter gets the
    /// same answer exactly once.
    private var waiters: [CheckedContinuation<LocationPoint, Error>] = []

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    var authorizationState: ForegroundLocationAuthorizationState {
        switch manager.authorizationStatus {
        case .notDetermined:
            .notDetermined
        case .authorizedAlways, .authorizedWhenInUse:
            .authorized
        case .denied, .restricted:
            .denied
        @unknown default:
            .denied
        }
    }

    func captureCurrentLocation() async throws -> LocationPoint {
        let authorizationStatus = manager.authorizationStatus
        switch authorizationStatus {
        case .notDetermined, .authorizedAlways, .authorizedWhenInUse:
            break
        case .denied, .restricted:
            throw ForegroundLocationCaptureError.authorizationDenied
        @unknown default:
            throw ForegroundLocationCaptureError.unavailable
        }

        return try await withCheckedThrowingContinuation { continuation in
            let isFirstWaiter = waiters.isEmpty
            waiters.append(continuation)
            guard isFirstWaiter else { return }
            if authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
        }
    }

    /// iOS can answer `requestLocation` at once with a location it already had. When that
    /// one is from `date` or earlier, this waits for a newer one.
    func captureLocation(takenAfter date: Date) async throws -> LocationPoint {
        let location = try await captureCurrentLocation()
        guard location.capturedAt <= date else { return location }
        return try await NewerLocationRequest(after: date).location()
    }

    private func finish(_ result: Result<LocationPoint, Error>) {
        let resumed = waiters
        waiters = []
        for waiter in resumed {
            waiter.resume(with: result)
        }
    }
}

extension ForegroundLocationCaptureService: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_: CLLocationManager) {
        Task { @MainActor in
            guard !waiters.isEmpty else {
                return
            }
            switch self.manager.authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse:
                self.manager.requestLocation()
            case .denied, .restricted:
                finish(.failure(ForegroundLocationCaptureError.authorizationDenied))
            case .notDetermined:
                break
            @unknown default:
                finish(.failure(ForegroundLocationCaptureError.unavailable))
            }
        }
    }

    nonisolated func locationManager(
        _: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let location = locations.last else {
            Task { @MainActor in
                finish(.failure(ForegroundLocationCaptureError.unavailable))
            }
            return
        }

        let point = LocationPoint(location)
        Task { @MainActor in
            finish(.success(point))
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError error: any Error) {
        let isDenied = (error as? CLError)?.code == .denied
        Task { @MainActor in
            finish(.failure(
                isDenied
                    ? ForegroundLocationCaptureError.authorizationDenied
                    : ForegroundLocationCaptureError.unavailable
            ))
        }
    }
}

/// Standard location updates until one is newer than `date`, for 15 seconds at most. The
/// first update can be the location iOS already had. The ones after it are new, also while
/// the phone lies still.
private final class NewerLocationRequest: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let date: Date
    private var continuation: CheckedContinuation<LocationPoint, Error>?
    private var timeout: Task<Void, Never>?

    init(after date: Date) {
        self.date = date
        super.init()
    }

    func location() async throws -> LocationPoint {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.startUpdatingLocation()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { return }
                self?.finish(.failure(ForegroundLocationCaptureError.unavailable))
            }
        }
    }

    private func finish(_ result: Result<LocationPoint, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeout?.cancel()
        manager.stopUpdatingLocation()
        continuation.resume(with: result)
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let point = LocationPoint(location)
        Task { @MainActor in
            guard point.capturedAt > date else { return }
            finish(.success(point))
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError error: any Error) {
        let code = (error as? CLError)?.code
        // Updates go on after "location unknown". iOS is still looking.
        guard code != .locationUnknown else { return }
        Task { @MainActor in
            finish(.failure(
                code == .denied
                    ? ForegroundLocationCaptureError.authorizationDenied
                    : ForegroundLocationCaptureError.unavailable
            ))
        }
    }
}

private nonisolated extension LocationPoint {
    init(_ location: CLLocation) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            accuracyMeters: location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil,
            capturedAt: location.timestamp,
            updatedAt: nil
        )
    }
}
