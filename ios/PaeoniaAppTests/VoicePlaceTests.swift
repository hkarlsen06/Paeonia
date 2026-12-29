import Testing
@testable import PaeoniaApp

struct VoicePlaceTests {
    @Test func theSoundGoesToTheEarAndPausesOnTheWayDown() {
        let place = VoicePlace.elsewhere.moved(isOnPhone: true, isInCall: false)
        #expect(place == .speaker)
        #expect(place.step(isNearEar: true) == .moveToEar)
        #expect(place.step(isNearEar: false) == nil)
        #expect(VoicePlace.ear.step(isNearEar: false) == .pause)
        #expect(VoicePlace.ear.step(isNearEar: true) == nil)
        // Taken down again before iOS had moved the sound.
        #expect(VoicePlace.movingToEar.step(isNearEar: false) == .pause)
    }

    /// iOS reports the move to the earpiece as a change of route too.
    @Test func theMoveItselfKeepsTheClipAtTheEar() {
        #expect(VoicePlace.movingToEar.moved(isOnPhone: true, isInCall: false) == .movingToEar)
        #expect(VoicePlace.ear.moved(isOnPhone: true, isInCall: false) == .ear)
    }

    @Test(arguments: [VoicePlace.speaker, .movingToEar, .ear, .elsewhere])
    func headphonesAndCallsKeepTheSound(place: VoicePlace) {
        for moved in [place.moved(isOnPhone: false, isInCall: false), place.moved(isOnPhone: true, isInCall: true)] {
            #expect(!moved.followsEar)
            #expect(moved.step(isNearEar: true) == nil)
            #expect(moved.step(isNearEar: false) == nil)
        }
    }

    @Test func theLastSecondPlaysAgainButNeverFromBeforeTheStart() {
        #expect(VoicePlace.startAtEar(from: 7.5) == 6.5)
        #expect(VoicePlace.startAtEar(from: 0.4) == 0)
    }
}
