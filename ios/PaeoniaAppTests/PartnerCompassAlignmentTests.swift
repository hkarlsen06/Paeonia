import Testing
@testable import PaeoniaApp

struct PartnerCompassAlignmentTests {
    private func taps(_ readings: [Double?]) -> [Bool] {
        var alignment = PartnerCompassAlignment()
        return readings.map { alignment.linesUp(direction: $0) }
    }

    @Test func tapsOnceWhileHeldOnThePartner() {
        #expect(taps([30, 12, 1.5, 0.5, -1, 2, -3, 1]) == [false, false, true, false, false, false, false, false])
    }

    @Test func tapsAgainOnlyAfterTurningPastTheWiderBand() {
        #expect(taps([1, 9, 1, 11, 1]) == [true, false, false, false, true])
    }

    @Test func tapsWhenSwingingAcrossBetweenReadings() {
        #expect(taps([20, 6, -5]) == [false, false, true])
    }

    @Test func aFullTurnCountsAsLinedUp() {
        #expect(taps([359, -361]) == [true, false])
    }

    @Test func aGapInReadingsIsNotASwingAcross() {
        #expect(taps([6, nil, -5]) == [false, false, false])
    }
}
