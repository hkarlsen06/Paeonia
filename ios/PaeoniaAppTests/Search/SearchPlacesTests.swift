import Foundation
import Testing
@testable import PaeoniaApp

/// What Search finds by where it was: the things on the Memories tab's map.
struct SearchPlacesTests {
    private let owner = UUID()
    private let partner = UUID()

    /// The one who sent a photo has its place on their own phone before the partner has guessed.
    @Test(arguments: ["Nyhavn", "København", "Danmark", "Denmark", "bursdagskake", "bilder fra juni 2024"])
    func aGuessMySpotRoundIsFoundOnlyOnceItIsGuessed(search: String) {
        var round = round(place: "Nyhavn", city: "København", country: "DK", isGuessed: false)
        round.takenOn = "2024-06-12"
        let photos = [round.photoMediaAssetID: PhotoContents(things: ["birthday_cake"])]
        let secret = SearchLibrary(SearchLocalContent(rounds: [round], photos: photos))
        #expect(secret.search(SearchQuery(search)).isEmpty)
        // Nor is its photo looked at.
        #expect(secret.photos.isEmpty)

        round.guess = GuessMySpotCoordinate(latitude: 59.91, longitude: 10.75)
        let guessed = SearchLibrary(SearchLocalContent(rounds: [round], photos: photos))
        #expect(guessed.search(SearchQuery(search)).all.map(\.destination) == [.guessMySpotRound(round.id)])
        #expect(guessed.photos.map(\.assetID) == [round.photoMediaAssetID])
    }

    /// The phone that saved a place named it in its own language.
    @Test func aCityIsFoundByItsNameInTheOtherLanguage() {
        let places = [
            ("København", "DK"), ("Florence", "IT"), ("Florence", "US"), ("Moscow", "US"), ("Prague 1", "CZ")
        ]
        let rounds = places.map { round(place: $0, city: $0, country: $1, isGuessed: true) }
        let library = SearchLibrary(SearchLocalContent(rounds: rounds))
        #expect(library.search(SearchQuery("copenhagen")).all.map(\.key) == [rounds[0].id])
        #expect(library.search(SearchQuery("praha")).all.map(\.key) == [rounds[4].id])
        // Not the ones in Alabama and Idaho.
        #expect(library.search(SearchQuery("firenze")).all.map(\.key) == [rounds[1].id])
        #expect(library.search(SearchQuery("moskva")).isEmpty)
    }

    private func round(place: String, city: String, country: String, isGuessed: Bool) -> RemoteGuessMySpotRound {
        var round = RemoteGuessMySpotRound(
            id: UUID(), roundNumber: 1, senderUserID: owner, guesserUserID: partner, photoMediaAssetID: UUID(),
            photoWidth: 4, photoHeight: 3, spotLatitude: 55.68, spotLongitude: 12.59, placeName: place,
            placeCity: city, placeCountryCode: country, sentAt: .now
        )
        if isGuessed { round.guess = GuessMySpotCoordinate(latitude: 59.91, longitude: 10.75) }
        return round
    }
}
