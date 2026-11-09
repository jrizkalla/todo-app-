import Testing
@testable import TODO

/// The words under the Today wallpaper. They stand in for the Progress card
/// until the user swipes up, so each has to be true of the day it describes.
struct TodayStatusTests {

    @Test func anEmptyDaySaysSo() {
        #expect(TodayStatus.phrase(done: 0, total: 0) == "Nothing scheduled today")
    }

    @Test func anUntouchedDayCountsWhatIsScheduled() {
        #expect(TodayStatus.phrase(done: 0, total: 1) == "1 to-do today")
        #expect(TodayStatus.phrase(done: 0, total: 5) == "5 to-dos today")
    }

    @Test func aFinishedDayIsAllDone() {
        #expect(TodayStatus.phrase(done: 4, total: 4) == "All done")
    }

    @Test func theLastCoupleAreCounted() {
        #expect(TodayStatus.phrase(done: 9, total: 10) == "1 left")
        #expect(TodayStatus.phrase(done: 8, total: 10) == "2 left")
        // Even when that is most of a short day.
        #expect(TodayStatus.phrase(done: 1, total: 3) == "2 left")
    }

    @Test func longerDaysReadAsAShare() {
        #expect(TodayStatus.phrase(done: 2, total: 10) == "8 to go")
        #expect(TodayStatus.phrase(done: 5, total: 10) == "Halfway done")
        #expect(TodayStatus.phrase(done: 6, total: 10) == "Halfway done")
        #expect(TodayStatus.phrase(done: 7, total: 9) == "2 left")
        #expect(TodayStatus.phrase(done: 9, total: 12) == "Almost there")
    }

    @Test func outOfRangeCountsAreClamped() {
        #expect(TodayStatus.phrase(done: 7, total: 5) == "All done")
        #expect(TodayStatus.phrase(done: -1, total: 3) == "3 to-dos today")
    }
}
