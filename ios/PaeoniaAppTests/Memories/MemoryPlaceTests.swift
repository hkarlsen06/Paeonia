import CoreLocation
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import PaeoniaApp

struct MemoryPlaceTests {
    private let bryggen = MemoryPlace.bryggen

    // MARK: - Photo location

    @Test func readsTheSpotAPhotoWasTakenAt() throws {
        let data = try photo(gps: [
            kCGImagePropertyGPSLatitude: 33.8688,
            kCGImagePropertyGPSLatitudeRef: "S",
            kCGImagePropertyGPSLongitude: 151.2093,
            kCGImagePropertyGPSLongitudeRef: "E",
        ])
        let coordinate = try #require(PhotoLocation.coordinate(in: data))
        #expect(abs(coordinate.latitude + 33.8688) < 0.0001)
        #expect(abs(coordinate.longitude - 151.2093) < 0.0001)
    }

    @Test func aPhotoWithoutLocationHasNoSpot() throws {
        #expect(PhotoLocation.coordinate(in: try photo(gps: nil)) == nil)
        #expect(PhotoLocation.coordinate(in: Data("not a photo".utf8)) == nil)
    }

    /// Some apps write 0, 0 when they have no fix. That is not a real spot.
    @Test func zeroZeroIsNotASpot() {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLongitude: 0.0]
        #expect(PhotoLocation.coordinate(fromGPS: gps) == nil)
    }

    @Test func photosTakenCloseTogetherCountAsOneSpot() async throws {
        let first = try photo(gps: [kCGImagePropertyGPSLatitude: 60.3975, kCGImagePropertyGPSLongitude: 5.3245])
        let near = try photo(gps: [kCGImagePropertyGPSLatitude: 60.3978, kCGImagePropertyGPSLongitude: 5.3247])
        let far = try photo(gps: [kCGImagePropertyGPSLatitude: 59.9075, kCGImagePropertyGPSLongitude: 10.7531])
        let spots = await PhotoLocation.spots(in: [first, near, try photo(gps: nil), far])
        #expect(spots.count == 2)
        #expect(abs((spots.last?.latitude ?? 0) - 59.9075) < 0.0001)
    }

    // MARK: - Place rules

    @Test func normalizedPlaceTrimsAndCutsToTheServersLimits() throws {
        let place = try #require(try MemoryDataService.normalizedPlace(MemoryPlace(
            name: "  " + String(repeating: "a", count: 200),
            latitude: 1,
            longitude: 2,
            city: "  ",
            countryCode: "no"
        )))
        // The server takes a name of up to 160 code points.
        #expect(place.name.count == 160)
        #expect(place.city == nil)
        // The server only takes a two capital letter code, so anything else is dropped.
        #expect(place.countryCode == nil)
        #expect(try MemoryDataService.normalizedPlace(bryggen) == bryggen)
        #expect(try MemoryDataService.normalizedPlace(nil) == nil)
    }

    @Test func normalizedPlaceRefusesAPlaceTheServerWouldRefuse() {
        for place in [
            MemoryPlace(name: " ", latitude: 1, longitude: 2, city: nil, countryCode: nil),
            MemoryPlace(name: "North", latitude: 91, longitude: 2, city: nil, countryCode: nil),
            MemoryPlace(name: "East", latitude: 1, longitude: .infinity, city: nil, countryCode: nil),
        ] {
            #expect(throws: MemoryDataServiceError.invalidPlace) {
                try MemoryDataService.normalizedPlace(place)
            }
        }
    }

    // MARK: - Map content

    @Test func totalsCountCitiesWithinTheirCountry() {
        let places = [
            bryggen,
            MemoryPlace(name: "Fløyen", latitude: 60.39, longitude: 5.34, city: "Bergen", countryCode: "NO"),
            MemoryPlace(name: "Opera", latitude: 59.9, longitude: 10.7, city: "Oslo", countryCode: "NO"),
            MemoryPlace(name: "Louvre", latitude: 48.86, longitude: 2.33, city: "Paris", countryCode: "FR"),
            MemoryPlace(name: "Paris", latitude: 33.66, longitude: -95.55, city: "Paris", countryCode: "US"),
            MemoryPlace(name: "At sea", latitude: 58, longitude: 3, city: nil, countryCode: nil),
        ]
        let totals = MemoryPlaceTotals(places: places)
        #expect(totals.countries == 3)
        #expect(totals.cities == 4)
        #expect(totals.isWorthShowing)
    }

    @Test func mapContentSplitsPlacedAndUnplacedInTimelineOrder() {
        let owner = UUID()
        let photo = UUID()
        let records = [
            record(owner: owner, title: "New", date: "2026-07-01", place: bryggen, photo: photo),
            record(owner: owner, title: "No place", date: "2026-06-01", place: nil, photo: nil),
            record(owner: owner, title: "Old", date: "2026-05-01", place: bryggen, photo: nil),
        ]
        let content = MemoriesMapContent(records: records)
        #expect(content.placed.map(\.title) == ["New", "Old"])
        #expect(content.placed.first?.photoAssetID == photo)
        #expect(content.placed.last?.photoAssetID == nil)
        #expect(content.unplaced.map(\.snapshot.title) == ["No place"])
    }

    @Test func gameRoundsJoinTheMapByDateAfterMemoriesOfTheSameDay() {
        let owner = UUID()
        let records = [
            record(owner: owner, title: "New", date: "2026-07-01", place: bryggen, photo: nil),
            record(owner: owner, title: "Old", date: "2026-05-01", place: bryggen, photo: nil),
        ]
        let round = { (title: String, date: String) in
            MemoryMapEntry(
                id: UUID(), title: title, memoryDate: date, place: .bryggen, photoAssetID: nil,
                kind: .guessMySpotRound
            )
        }
        let content = MemoriesMapContent(
            records: records,
            rounds: [round("Newest round", "2026-08-01"), round("Same day", "2026-07-01")]
        )
        #expect(content.placed.map(\.title) == ["Newest round", "New", "Same day", "Old"])
        #expect(content.placedMemories.map(\.title) == ["New", "Old"])
        #expect(content.totals == MemoryPlaceTotals(places: [.bryggen]))
    }

    // MARK: - Photo day

    @Test func readsTheDayOnTheClockWhereAPhotoWasTaken() throws {
        #expect(PhotoDay.day(in: try photo(gps: nil, takenAt: "2026:12:26 23:40:00")) == "2026-12-26")
        #expect(PhotoDay.day(in: try photo(gps: nil)) == nil)
        // A camera whose clock was never set, and a day that doesn't exist.
        #expect(PhotoDay.day(fromTimestamp: "0000:00:00 00:00:00") == nil)
        #expect(PhotoDay.day(fromTimestamp: "2026:02:30 10:00:00") == nil)
    }

    @Test func aMemoryStartsOnTheDayMostPhotosAreFromAndNeverAfterToday() {
        let today = "2026-12-27"
        #expect(PhotoDay.defaultDay(of: ["2025-06-01", "2026-12-26", "2026-12-26"], today: today) == "2026-12-26")
        // A weekend with one photo from each day starts on its first day.
        #expect(PhotoDay.defaultDay(of: ["2026-12-20", "2026-12-18", "2026-12-19"], today: today) == "2026-12-18")
        #expect(PhotoDay.defaultDay(of: ["2026-12-28", "2026-12-28", "2026-12-27"], today: today) == "2026-12-27")
        #expect(PhotoDay.defaultDay(of: ["2026-12-28"], today: today) == nil)
    }

    // MARK: - Helpers

    private func photo(gps: [CFString: Any]?, takenAt timestamp: String? = nil) throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let cgImage = try #require(image.cgImage)
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        )
        var properties: [CFString: Any] = [:]
        properties[kCGImagePropertyGPSDictionary] = gps
        properties[kCGImagePropertyExifDictionary] = timestamp.map { [kCGImagePropertyExifDateTimeOriginal: $0] }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func record(owner: UUID, title: String, date: String, place: MemoryPlace?, photo: UUID?) -> MemoryRecord {
        let now = Date(timeIntervalSince1970: 1_000)
        return MemoryRecord(
            snapshot: MemorySnapshot(
                ownerUserID: owner,
                memoryID: UUID(),
                coupleID: UUID(),
                title: title,
                memoryDate: date,
                place: place,
                createdByUserID: owner,
                lastEditedByUserID: owner,
                revision: 1,
                moderationStatus: .visible,
                deletedAt: nil,
                createdAt: now,
                updatedAt: now,
                syncUpdatedAt: now,
                ownNote: nil,
                partnerNote: nil,
                visibleMemoryMediaIDs: [],
                visibleMediaAssetIDs: photo.map { [$0] } ?? [],
                media: photo.map {
                    [MemoryMediaSnapshot(
                        memoryMediaID: UUID(), mediaAssetID: $0, ownerUserID: owner, sortOrder: 0, updatedAt: now
                    )]
                } ?? [],
                threadID: nil,
                visitID: nil
            )
        )
    }
}

extension MemoryPlace {
    static let bryggen = MemoryPlace(
        name: "Bryggen",
        latitude: 60.3975,
        longitude: 5.3245,
        city: "Bergen",
        countryCode: "NO"
    )
}
